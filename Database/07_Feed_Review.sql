/* =====================================================================
   Feed Sale Review  -  Database objects (FeedReview.aspx)
   Source : dbo.AreaDMPoultry + dbo.AreaDMPoultry_det (feed lines only)
            outstanding from the PHOE accounts ledger (VENTRY_PHOE_2627 + ACC_HEAD_PHOE_2627)
   Run 03_Customer_Outstanding.sql first. Safe to re-run.

   WHICH LINES ARE "FEED"      -> dbo.fn_Feed_IsFeed   (edit the rules there)
   BROILER / LAYER / SONALI    -> dbo.fn_Feed_Group    (edit the rules there)
   SALESPERSON                 -> table dbo.FeedSalesperson (fill it in, see below)
   OUTSTANDING                 -> the PHOE accounts ledger (AreaTrPoultry has no feed payments):
                                  dbo.vw_FeedLedger   -> VENTRY_PHOE_2627   (debits / credits)
                                  dbo.vw_FeedAccounts -> ACC_HEAD_PHOE_2627 (opening balance, name, city)
                                  Change both table names when the financial year changes.
                                  Customer link: AreaDMPoultry.Code = account_code / Acc_head_code.
   ===================================================================== */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

/* ---------------------------------------------------------------------
   1. Salesperson mapping (your tables have no salesperson column)
      One row per customer code, or per area code for a whole area.
      A customer-code row wins over an area row. Customers with no
      match show as "Unassigned".
        INSERT dbo.FeedSalesperson (Code, AreaCode, Salesperson) VALUES ('P101', NULL, 'Satish');
        INSERT dbo.FeedSalesperson (Code, AreaCode, Salesperson) VALUES (NULL, 'A03', 'Tiwari Sir');
   --------------------------------------------------------------------- */
IF OBJECT_ID('dbo.FeedSalesperson', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.FeedSalesperson (
        id          int IDENTITY(1, 1) NOT NULL CONSTRAINT PK_FeedSalesperson PRIMARY KEY,
        Code        varchar(50)  NULL,      -- customer code (AreaDMPoultry.Code)
        AreaCode    varchar(50)  NULL,      -- or a whole area
        Salesperson varchar(100) NOT NULL,
        CONSTRAINT CK_FeedSalesperson_Target CHECK (Code IS NOT NULL OR AreaCode IS NOT NULL)
    );
    CREATE INDEX IX_FeedSalesperson_Code ON dbo.FeedSalesperson (Code);
    CREATE INDEX IX_FeedSalesperson_Area ON dbo.FeedSalesperson (AreaCode);
END
GO

IF OBJECT_ID('dbo.usp_FeedReview', 'P')       IS NOT NULL DROP PROCEDURE dbo.usp_FeedReview;
IF OBJECT_ID('dbo.usp_FeedReview_Filters', 'P') IS NOT NULL DROP PROCEDURE dbo.usp_FeedReview_Filters;
IF OBJECT_ID('dbo.fn_Feed_Lines', 'IF')       IS NOT NULL DROP FUNCTION dbo.fn_Feed_Lines;
IF OBJECT_ID('dbo.fn_Feed_IsFeed', 'FN')      IS NOT NULL DROP FUNCTION dbo.fn_Feed_IsFeed;
IF OBJECT_ID('dbo.fn_Feed_Group', 'FN')       IS NOT NULL DROP FUNCTION dbo.fn_Feed_Group;
IF OBJECT_ID('dbo.vw_FeedLedger', 'V')        IS NOT NULL DROP VIEW dbo.vw_FeedLedger;
IF OBJECT_ID('dbo.vw_FeedAccounts', 'V')      IS NOT NULL DROP VIEW dbo.vw_FeedAccounts;
GO

/* ---------------------------------------------------------------------
   1b. PHOE accounts of the current financial year (feed outstanding).
       Use ONE year: each year's table carries its own opening balance.
       If VENTRY_PHOE also holds opening-balance vouchers, set the two
       opening columns in vw_FeedAccounts to 0 so it is not counted twice.
   --------------------------------------------------------------------- */
CREATE VIEW dbo.vw_FeedLedger
AS
SELECT  Acc_head_code, Acc_head, Vou_type, Vou_no, Vou_date, dramt, cramt, Pay_mode, Cheque_no, Narration, Group_name, id
FROM    dbo.VENTRY_PHOE_2627;
GO

CREATE VIEW dbo.vw_FeedAccounts
AS
SELECT  AccCode   = account_code,
        AccName   = account_head_name,
        City      = city,
        OpeningDr = ISNULL(opening_dr, 0),
        OpeningCr = ISNULL(opening_cr, 0)
FROM    dbo.ACC_HEAD_PHOE_2627;
GO

/* ---------------------------------------------------------------------
   2. Rules - edit these two functions if your product names differ
   --------------------------------------------------------------------- */
CREATE FUNCTION dbo.fn_Feed_IsFeed (@Product varchar(200), @Hsn varchar(50))
RETURNS bit
WITH SCHEMABINDING
AS
BEGIN
    RETURN CASE
        WHEN @Hsn LIKE '2309%'          THEN 1   -- HSN 2309 = animal / poultry feed
        WHEN @Product LIKE '%feed%'     THEN 1
        WHEN @Product LIKE '%crumb%'    THEN 1
        WHEN @Product LIKE '%mash%'     THEN 1
        WHEN @Product LIKE '%pellet%'   THEN 1
        WHEN @Product LIKE '%bronix%'   THEN 1
        WHEN @Product LIKE '%laynix%'   THEN 1
        WHEN @Product LIKE '%sonali%'   THEN 1
        ELSE 0 END;
END
GO

CREATE FUNCTION dbo.fn_Feed_Group (@Product varchar(200))
RETURNS varchar(20)
WITH SCHEMABINDING
AS
BEGIN
    RETURN CASE
        WHEN @Product LIKE '%sonali%'                                   THEN 'Sonali'
        WHEN @Product LIKE '%layer%'  OR @Product LIKE '%laynix%'       THEN 'Layer'
        WHEN @Product LIKE '%broil%'  OR @Product LIKE '%bronix%'       THEN 'Broiler'
        ELSE 'Other' END;
END
GO

/* ---------------------------------------------------------------------
   3. Feed lines (one row per DM line that is feed)
   --------------------------------------------------------------------- */
CREATE FUNCTION dbo.fn_Feed_Lines (@From date, @To date, @AreaCode varchar(50))
RETURNS TABLE
AS
RETURN
    SELECT  LineId   = d.id,
            HeadId   = h.id,
            h.DMNo,
            DMDate   = CAST(h.DMDate AS date),
            AreaCode = ISNULL(h.AreaCode, ''),
            Area     = ISNULL(h.Area, ''),
            CustKey  = CAST(ISNULL(NULLIF(LTRIM(RTRIM(h.Code)), ''), '#' + ISNULL(h.CName, '')) AS varchar(200)),
            Code     = ISNULL(h.Code, ''),
            CName    = ISNULL(h.CName, ''),
            Product  = ISNULL(NULLIF(LTRIM(RTRIM(d.Product)), ''), '(blank)'),
            Grp      = dbo.fn_Feed_Group(d.Product),
            QtyNos   = ISNULL(d.QtyNos, 0),
            QtyKg    = ISNULL(d.QtyKg, 0),
            Amount   = ISNULL(d.Amount, 0),
            /* sales value = amount + tax (feed is normally nil-rated, so tax is 0) */
            Sales    = CAST(ISNULL(d.Amount, 0) + ISNULL(d.TaxValue, 0) AS decimal(18, 2))
    FROM   (/* one header per DM: if the same DMNo + session + area was saved twice,
               its lines would otherwise be counted twice (double KG and sales) */
            SELECT x.*, rn = ROW_NUMBER() OVER (PARTITION BY x.DMNo, x.[session], x.AreaCode ORDER BY x.id DESC)
            FROM dbo.AreaDMPoultry x
           ) h
    JOIN    dbo.AreaDMPoultry_det d
            ON d.DMNo = h.DMNo AND d.[Session] = h.[session] AND d.AreaCode = h.AreaCode
    WHERE   h.rn = 1
      AND   h.DMDate IS NOT NULL
      AND  (@From IS NULL OR h.DMDate >= @From)
      AND  h.DMDate < DATEADD(DAY, 1, CAST(@To AS datetime))
      AND  (@AreaCode IS NULL OR h.AreaCode = @AreaCode)
      AND  dbo.fn_Feed_IsFeed(d.Product, d.HsnCode) = 1;
GO

/* ---------------------------------------------------------------------
   4. Filters : areas, first / last feed date
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.usp_FeedReview_Filters
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Today date = CAST(GETDATE() AS date);

    SELECT AreaCode, Area = MAX(Area)
    FROM dbo.fn_Feed_Lines(NULL, @Today, NULL)
    WHERE AreaCode <> ''
    GROUP BY AreaCode
    ORDER BY MAX(Area), AreaCode;

    SELECT FirstDate = MIN(DMDate), LastDate = MAX(DMDate), Today = @Today
    FROM dbo.fn_Feed_Lines(NULL, @Today, NULL);
END
GO

/* ---------------------------------------------------------------------
   5. The review - 7 result sets
      @From / @To : the period (inclusive)
      @FeedGroup  : 'Broiler' | 'Layer' | 'Sonali' | 'Other' | NULL (all)
      Outstanding is as on @To for every feed customer: their balance in
      the PHOE accounts ledger (VENTRY_PHOE + opening from ACC_HEAD_PHOE).
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.usp_FeedReview
    @From      date,
    @To        date,
    @AreaCode  varchar(50) = NULL,
    @FeedGroup varchar(20) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @AreaCode  = NULLIF(LTRIM(RTRIM(@AreaCode)), '');
    SET @FeedGroup = NULLIF(LTRIM(RTRIM(@FeedGroup)), '');
    IF @To IS NULL SET @To = CAST(GETDATE() AS date);
    IF @From IS NULL OR @From > @To SET @From = DATEFROMPARTS(YEAR(@To) - CASE WHEN MONTH(@To) < 4 THEN 1 ELSE 0 END, 4, 1);

    /* feed lines in the period */
    SELECT * INTO #f FROM dbo.fn_Feed_Lines(@From, @To, @AreaCode)
    WHERE @FeedGroup IS NULL OR Grp = @FeedGroup
    OPTION (RECOMPILE);

    /* feed customers (bought feed at any time up to @To) and their outstanding as on @To */
    SELECT DISTINCT CustKey INTO #fc FROM dbo.fn_Feed_Lines(NULL, @To, @AreaCode);

    /* ---- outstanding from the PHOE ledger as on @To ----
       opening balance (ACC_HEAD) + debits - credits; credits are adjusted
       against the oldest debits first (opening balance first), and what is
       left on each debit is aged from its voucher date. */
    DECLARE @FYStart date = (SELECT MIN(Vou_date) FROM dbo.vw_FeedLedger);
    SET @FYStart = ISNULL(@FYStart, @To);
    SET @FYStart = DATEFROMPARTS(YEAR(@FYStart) - CASE WHEN MONTH(@FYStart) < 4 THEN 1 ELSE 0 END, 4, 1);

    SELECT  AccCode = l.Acc_head_code, l.Vou_type, l.Vou_no,
            VouDate = CAST(MIN(l.Vou_date) AS date),
            Dr = SUM(ISNULL(l.dramt, 0)), Cr = SUM(ISNULL(l.cramt, 0))
    INTO    #lv
    FROM    dbo.vw_FeedLedger l
    JOIN    #fc ON #fc.CustKey = l.Acc_head_code
    WHERE   l.Vou_date < DATEADD(DAY, 1, CAST(@To AS datetime))
    GROUP BY l.Acc_head_code, l.Vou_type, l.Vou_no;

    INSERT  #lv (AccCode, Vou_type, Vou_no, VouDate, Dr, Cr)
    SELECT  a.AccCode, 'Opening', 'Balance b/f', @FYStart, a.OpeningDr, a.OpeningCr
    FROM    dbo.vw_FeedAccounts a
    JOIN    #fc ON #fc.CustKey = a.AccCode
    WHERE   a.OpeningDr <> a.OpeningCr AND @FYStart <= @To;

    ;WITH D AS (SELECT AccCode, Vou_type, Vou_no, VouDate, Amount = Dr - Cr FROM #lv WHERE Dr > Cr),
          C AS (SELECT D.*, Cum = SUM(D.Amount) OVER (PARTITION BY D.AccCode
                         ORDER BY D.VouDate, CASE WHEN D.Vou_type = 'Opening' THEN 0 ELSE 1 END, D.Vou_type, D.Vou_no ROWS UNBOUNDED PRECEDING)
                FROM D),
          P AS (SELECT AccCode, Paid = SUM(Cr - Dr) FROM #lv WHERE Cr > Dr GROUP BY AccCode)
    SELECT  C.AccCode,
            Outstanding = C.Amount - x.Adj,
            Days = DATEDIFF(DAY, C.VouDate, @To)
    INTO    #la
    FROM    C
    LEFT JOIN P ON P.AccCode = C.AccCode
    CROSS APPLY (SELECT Paid = ISNULL(P.Paid, 0)) pp
    CROSS APPLY (SELECT Adj = CASE WHEN pp.Paid >= C.Cum            THEN C.Amount
                                   WHEN pp.Paid <= C.Cum - C.Amount THEN 0
                                   ELSE pp.Paid - (C.Cum - C.Amount) END) x;

    SELECT  CustKey = la.AccCode,
            Outstanding = SUM(CASE WHEN la.Outstanding > 0 THEN la.Outstanding ELSE 0 END),
            B0 = SUM(CASE WHEN la.Days <= 30                     AND la.Outstanding > 0 THEN la.Outstanding ELSE 0 END),
            B1 = SUM(CASE WHEN la.Days BETWEEN 31 AND 60         AND la.Outstanding > 0 THEN la.Outstanding ELSE 0 END),
            B2 = SUM(CASE WHEN la.Days BETWEEN 61 AND 90         AND la.Outstanding > 0 THEN la.Outstanding ELSE 0 END),
            B3 = SUM(CASE WHEN la.Days BETWEEN 91 AND 180        AND la.Outstanding > 0 THEN la.Outstanding ELSE 0 END),
            B4 = SUM(CASE WHEN la.Days > 180                     AND la.Outstanding > 0 THEN la.Outstanding ELSE 0 END),
            MaxDays = MAX(CASE WHEN la.Outstanding > 0 THEN la.Days END),
            Code = la.AccCode, CName = MAX(ISNULL(ac.AccName, '')), Area = MAX(ISNULL(ac.City, '')), AreaCode = ''
    INTO    #os
    FROM    #la la
    LEFT JOIN dbo.vw_FeedAccounts ac ON ac.AccCode = la.AccCode
    GROUP BY la.AccCode;

    /* last feed billing per customer (any time up to @To) */
    SELECT CustKey, LastFeedDate = MAX(DMDate) INTO #last
    FROM dbo.fn_Feed_Lines(NULL, @To, @AreaCode)
    WHERE @FeedGroup IS NULL OR Grp = @FeedGroup
    GROUP BY CustKey;

    /* customers: period sales FULL JOIN outstanding */
    ;WITH S AS (
        SELECT  CustKey, Code = MAX(Code), CName = MAX(CName), Area = MAX(Area), AreaCode = MAX(AreaCode),
                Sales = SUM(Sales), QtyKg = SUM(QtyKg), QtyNos = SUM(QtyNos),
                DMs = COUNT(DISTINCT HeadId),
                Months = COUNT(DISTINCT DATEADD(MONTH, DATEDIFF(MONTH, 0, DMDate), 0)),
                FirstDate = MIN(DMDate), LastDate = MAX(DMDate)
        FROM #f GROUP BY CustKey
    )
    SELECT  CustKey   = COALESCE(S.CustKey, O.CustKey),
            Code      = COALESCE(NULLIF(S.Code, ''), O.Code, ''),
            CName     = COALESCE(NULLIF(S.CName, ''), O.CName, ''),
            Area      = COALESCE(NULLIF(S.Area, ''), O.Area, ''),
            AreaCode  = COALESCE(NULLIF(S.AreaCode, ''), O.AreaCode, ''),
            Sales     = ISNULL(S.Sales, 0), QtyKg = ISNULL(S.QtyKg, 0), QtyNos = ISNULL(S.QtyNos, 0),
            DMs       = ISNULL(S.DMs, 0), Months = ISNULL(S.Months, 0),
            S.FirstDate, S.LastDate, L.LastFeedDate,
            Outstanding = ISNULL(O.Outstanding, 0),
            B0 = ISNULL(O.B0, 0), B1 = ISNULL(O.B1, 0), B2 = ISNULL(O.B2, 0), B3 = ISNULL(O.B3, 0), B4 = ISNULL(O.B4, 0),
            MaxDays = ISNULL(O.MaxDays, 0)
    INTO    #c0
    FROM    S
    FULL OUTER JOIN (SELECT * FROM #os WHERE Outstanding > 0) O ON O.CustKey = S.CustKey
    LEFT JOIN #last L ON L.CustKey = COALESCE(S.CustKey, O.CustKey);

    /* salesperson: customer-code row first, then area row */
    SELECT  c.*, Salesperson = ISNULL(sp.Salesperson, 'Unassigned')
    INTO    #c
    FROM    #c0 c
    OUTER APPLY (
        SELECT TOP (1) m.Salesperson
        FROM dbo.FeedSalesperson m
        WHERE (m.Code IS NOT NULL AND m.Code = c.Code)
           OR (m.Code IS NULL AND m.AreaCode = c.AreaCode)
        ORDER BY CASE WHEN m.Code IS NOT NULL THEN 0 ELSE 1 END, m.id
    ) sp;

    /* ===== Result 1 : headline figures ===== */
    DECLARE @TotQty decimal(18, 2) = (SELECT ISNULL(SUM(QtyKg), 0) FROM #f);
    SELECT  Sales      = ISNULL((SELECT SUM(Sales) FROM #f), 0),
            QtyKg      = @TotQty,
            QtyNos     = ISNULL((SELECT SUM(QtyNos) FROM #f), 0),
            Customers  = (SELECT COUNT(DISTINCT CustKey) FROM #f),
            DMs        = (SELECT COUNT(DISTINCT HeadId) FROM #f),
            Products   = (SELECT COUNT(DISTINCT Product) FROM #f),
            DataFrom   = (SELECT MIN(DMDate) FROM #f),
            DataTo     = (SELECT MAX(DMDate) FROM #f),
            Top10QtyShare = CASE WHEN @TotQty > 0
                                 THEN (SELECT SUM(QtyKg) FROM (SELECT TOP (10) QtyKg FROM #c ORDER BY QtyKg DESC) t) * 100.0 / @TotQty
                                 ELSE 0 END,
            Outstanding     = ISNULL((SELECT SUM(Outstanding) FROM #c), 0),
            CustomersWithDue = (SELECT COUNT(*) FROM #c WHERE Outstanding > 0),
            SalespersonRows = (SELECT COUNT(*) FROM dbo.FeedSalesperson),
            PeriodFrom = @From, PeriodTo = @To;

    /* ===== Result 2 : month-wise ===== */
    SELECT  MonthStart = DATEADD(MONTH, DATEDIFF(MONTH, 0, DMDate), 0),
            Sales = SUM(Sales), QtyKg = SUM(QtyKg), Customers = COUNT(DISTINCT CustKey), DMs = COUNT(DISTINCT HeadId)
    FROM #f
    GROUP BY DATEADD(MONTH, DATEDIFF(MONTH, 0, DMDate), 0)
    ORDER BY 1;

    /* ===== Result 3 : feed groups ===== */
    SELECT Grp, Sales = SUM(Sales), QtyKg = SUM(QtyKg), Customers = COUNT(DISTINCT CustKey)
    FROM #f GROUP BY Grp ORDER BY SUM(Sales) DESC;

    /* ===== Result 4 : products ===== */
    SELECT  Product, Grp = MAX(Grp), Sales = SUM(Sales), QtyKg = SUM(QtyKg), QtyNos = SUM(QtyNos),
            AvgRate = CASE WHEN SUM(QtyKg) > 0 THEN SUM(Amount) / SUM(QtyKg) ELSE 0 END,
            Customers = COUNT(DISTINCT CustKey)
    FROM #f GROUP BY Product ORDER BY SUM(Sales) DESC;

    /* ===== Result 5 : salesperson-wise ===== */
    SELECT  Salesperson, Sales = SUM(Sales), QtyKg = SUM(QtyKg),
            Customers = SUM(CASE WHEN Sales > 0 THEN 1 ELSE 0 END),
            Outstanding = SUM(Outstanding),
            CustomersWithDue = SUM(CASE WHEN Outstanding > 0 THEN 1 ELSE 0 END)
    FROM #c GROUP BY Salesperson ORDER BY SUM(Sales) DESC;

    /* ===== Result 6 : customers ===== */
    SELECT * FROM #c ORDER BY Sales DESC, Outstanding DESC;

    /* ===== Result 7 : month x customer (for the detailed table) ===== */
    SELECT  CustKey, MonthStart = DATEADD(MONTH, DATEDIFF(MONTH, 0, DMDate), 0), Sales = SUM(Sales), QtyKg = SUM(QtyKg)
    FROM #f GROUP BY CustKey, DATEADD(MONTH, DATEDIFF(MONTH, 0, DMDate), 0);
END
GO
