/* =====================================================================
   Feed Sale Review from the PHOE accounts ledger  (FeedReview.aspx)

   Source: VENTRY_PHOE_2627 (through dbo.vw_FeedLedger)
     - A feed sale = a voucher with a row on the ledger account
       SALE OF FEED. Sales value = that row's credit - debit, so returns
       booked to the same ledger reduce sales.
     - Customer = the CUSTOMER-group account on the same voucher.
     - Products, KG, bags and rate are read from the narration by the
       web app (App_Code/FeedReviewService.cs), e.g.
         BY DMNO/1344/BJFS DATE 23/11/2026 BEING SALE OF BRONIX BROILER
         FINISHER CRUMBS QTY NOS 120 KG 6000.00 @ 46.80
     - Area = the code after DMNO/<no>/ in the narration; for vouchers
       without a DM number, the customer's latest AreaDMPoultry area.
     - Outstanding = the customer's PHOE ledger balance as on the end
       date, aged oldest first (same as before).

   Run after 07_Feed_Review.sql (salesperson table) and 10 (views).
   Safe to re-run. SQL Server 2012 or later.
   ===================================================================== */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

IF OBJECT_ID('dbo.usp_FeedReview_Ledger', 'P')  IS NOT NULL DROP PROCEDURE dbo.usp_FeedReview_Ledger;
IF OBJECT_ID('dbo.usp_FeedReview_Filters', 'P') IS NOT NULL DROP PROCEDURE dbo.usp_FeedReview_Filters;
IF OBJECT_ID('dbo.vw_FeedSaleVouchers', 'V')    IS NOT NULL DROP VIEW dbo.vw_FeedSaleVouchers;
GO

/* PHOE ledger views (re-made here so the ledger view has Group_name) */
IF OBJECT_ID('dbo.vw_FeedLedger', 'V') IS NOT NULL DROP VIEW dbo.vw_FeedLedger;
EXEC (N'CREATE VIEW dbo.vw_FeedLedger
AS
SELECT  Acc_head_code, Acc_head, Vou_type, Vou_no, Vou_date, dramt, cramt, Pay_mode, Cheque_no, Narration, Group_name, id
FROM    dbo.VENTRY_PHOE_2627;');
IF OBJECT_ID('dbo.vw_FeedAccounts', 'V') IS NULL
    EXEC (N'CREATE VIEW dbo.vw_FeedAccounts
AS
SELECT  AccCode   = account_code,
        AccName   = account_head_name,
        City      = city,
        OpeningDr = ISNULL(opening_dr, 0),
        OpeningCr = ISNULL(opening_cr, 0)
FROM    dbo.ACC_HEAD_PHOE_2627;');
IF OBJECT_ID('dbo.FeedSalesperson', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.FeedSalesperson (
        id          int IDENTITY(1, 1) PRIMARY KEY,
        Code        varchar(50)  NULL,
        AreaCode    varchar(50)  NULL,
        Salesperson varchar(100) NOT NULL
    );
END
GO

/* ---------------------------------------------------------------------
   1. One row per feed sale voucher.
      EDIT HERE if the sales ledger is renamed:  s.Acc_head LIKE 'SALE OF FEED%'
      (or use its code:  s.Acc_head_code = '**SABE0001')
   --------------------------------------------------------------------- */
CREATE VIEW dbo.vw_FeedSaleVouchers
AS
WITH S AS (
    SELECT  s.Vou_type, s.Vou_no,
            VouDate   = CAST(MIN(s.Vou_date) AS date),
            Sales     = CAST(SUM(ISNULL(s.cramt, 0) - ISNULL(s.dramt, 0)) AS decimal(18, 2)),
            SaleCode  = MAX(s.Acc_head_code),
            Narration = MAX(ISNULL(s.Narration, ''))
    FROM    dbo.vw_FeedLedger s
    WHERE   s.Acc_head LIKE 'SALE OF FEED%'
    GROUP BY s.Vou_type, s.Vou_no
)
SELECT  S.Vou_type, S.Vou_no, S.VouDate, S.Sales,
        AccCode   = ISNULL(cu.Acc_head_code, ''),
        CName     = COALESCE(NULLIF(ac.AccName, ''), cu.Acc_head, ''),
        Narration = CAST(COALESCE(NULLIF(S.Narration, ''), cu.Narration, '') AS varchar(1000)),
        DMNo      = CAST(CASE WHEN p.Slash > 0 THEN LEFT(p.Rest, p.Slash - 1) ELSE '' END AS varchar(30)),
        AreaCode  = CAST(CASE WHEN p.Slash > 0
                              THEN LEFT(SUBSTRING(p.Rest, p.Slash + 1, 40), PATINDEX('%[^A-Za-z0-9]%', SUBSTRING(p.Rest, p.Slash + 1, 40) + ' ') - 1)
                              ELSE '' END AS varchar(50))
FROM    S
OUTER APPLY (   /* the customer on the same voucher */
    SELECT TOP (1) l.Acc_head_code, l.Acc_head, l.Narration
    FROM   dbo.vw_FeedLedger l
    WHERE  l.Vou_type = S.Vou_type AND l.Vou_no = S.Vou_no
      AND  l.Acc_head_code <> S.SaleCode
      AND  l.Group_name = 'CUSTOMER'
    ORDER BY ABS(ISNULL(l.dramt, 0) - ISNULL(l.cramt, 0)) DESC
) cu
LEFT JOIN dbo.vw_FeedAccounts ac ON ac.AccCode = cu.Acc_head_code
CROSS APPLY (SELECT Pos = CHARINDEX('DMNO/', COALESCE(NULLIF(S.Narration, ''), cu.Narration, ''))) d
CROSS APPLY (SELECT Rest = CASE WHEN d.Pos > 0 THEN SUBSTRING(COALESCE(NULLIF(S.Narration, ''), cu.Narration, ''), d.Pos + 5, 60) ELSE '' END) r
CROSS APPLY (SELECT r.Rest, Slash = CHARINDEX('/', r.Rest)) p;
GO

/* ---------------------------------------------------------------------
   2. Filters : areas (from the narration) and first / last sale date
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.usp_FeedReview_Filters
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Today date = CAST(GETDATE() AS date);

    SELECT  v.AreaCode, Area = ISNULL(MAX(n.Area), v.AreaCode)
    FROM   (SELECT DISTINCT AreaCode FROM dbo.vw_FeedSaleVouchers WHERE AreaCode <> '') v
    LEFT JOIN (SELECT AreaCode, Area = MAX(Area) FROM dbo.AreaDMPoultry GROUP BY AreaCode) n ON n.AreaCode = v.AreaCode
    GROUP BY v.AreaCode
    ORDER BY 2, 1;

    SELECT FirstDate = MIN(VouDate), LastDate = MAX(VouDate), Today = @Today
    FROM dbo.vw_FeedSaleVouchers;
END
GO

/* ---------------------------------------------------------------------
   3. Data for the review (the web app reads the narrations and builds
      the totals). Every feed sale voucher up to @To, so the app can work
      out the period and the last feed date.
        Result 1 : vouchers
        Result 2 : feed customers with outstanding as on @To + salesperson
        Result 3 : info
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.usp_FeedReview_Ledger
    @To       date,
    @AreaCode varchar(50) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @AreaCode = NULLIF(LTRIM(RTRIM(@AreaCode)), '');
    IF @To IS NULL SET @To = CAST(GETDATE() AS date);
    DECLARE @Next datetime = DATEADD(DAY, 1, CAST(@To AS datetime));

    SELECT AreaCode, Area = MAX(Area) INTO #an FROM dbo.AreaDMPoultry WHERE ISNULL(AreaCode, '') <> '' GROUP BY AreaCode;

    /* vouchers; no DM number in the narration -> customer's latest DM area */
    SELECT  v.Vou_type, v.Vou_no, v.VouDate, v.Sales,
            CustKey  = CAST(CASE WHEN v.AccCode <> '' THEN v.AccCode ELSE '#' + v.CName END AS varchar(200)),
            Code     = v.AccCode, v.CName,
            AreaCode = CAST(COALESCE(NULLIF(v.AreaCode, ''), h.AreaCode, '') AS varchar(50)),
            v.DMNo, v.Narration
    INTO    #v
    FROM    dbo.vw_FeedSaleVouchers v
    OUTER APPLY (SELECT TOP (1) x.AreaCode FROM dbo.AreaDMPoultry x
                 WHERE v.AreaCode = '' AND x.Code = v.AccCode
                 ORDER BY x.DMDate DESC, x.id DESC) h
    WHERE   v.VouDate < @Next
    OPTION (RECOMPILE);

    IF @AreaCode IS NOT NULL DELETE #v WHERE AreaCode <> @AreaCode;

    /* customers: latest area, name */
    SELECT  c.CustKey, c.Code, c.CName, c.AreaCode, Area = ISNULL(n.Area, c.AreaCode)
    INTO    #fc
    FROM   (SELECT CustKey, Code, CName, AreaCode,
                   rn = ROW_NUMBER() OVER (PARTITION BY CustKey ORDER BY VouDate DESC, Vou_no DESC)
            FROM #v) c
    LEFT JOIN #an n ON n.AreaCode = c.AreaCode
    WHERE   c.rn = 1;

    /* ---- outstanding from the PHOE ledger as on @To (oldest first) ---- */
    DECLARE @FYStart date = (SELECT MIN(Vou_date) FROM dbo.vw_FeedLedger);
    SET @FYStart = ISNULL(@FYStart, @To);
    SET @FYStart = DATEFROMPARTS(YEAR(@FYStart) - CASE WHEN MONTH(@FYStart) < 4 THEN 1 ELSE 0 END, 4, 1);

    SELECT  AccCode = l.Acc_head_code, l.Vou_type, l.Vou_no,
            VouDate = CAST(MIN(l.Vou_date) AS date),
            Dr = SUM(ISNULL(l.dramt, 0)), Cr = SUM(ISNULL(l.cramt, 0))
    INTO    #lv
    FROM    dbo.vw_FeedLedger l
    JOIN    #fc ON #fc.Code = l.Acc_head_code
    WHERE   l.Vou_date < @Next
    GROUP BY l.Acc_head_code, l.Vou_type, l.Vou_no;

    INSERT  #lv (AccCode, Vou_type, Vou_no, VouDate, Dr, Cr)
    SELECT  a.AccCode, 'Opening', 'Balance b/f', @FYStart, a.OpeningDr, a.OpeningCr
    FROM    dbo.vw_FeedAccounts a
    JOIN    #fc ON #fc.Code = a.AccCode
    WHERE   a.OpeningDr <> a.OpeningCr AND @FYStart <= @To;

    ;WITH D AS (SELECT AccCode, Vou_type, Vou_no, VouDate, Amount = Dr - Cr FROM #lv WHERE Dr > Cr),
          C AS (SELECT D.*, Cum = SUM(D.Amount) OVER (PARTITION BY D.AccCode
                         ORDER BY D.VouDate, CASE WHEN D.Vou_type = 'Opening' THEN 0 ELSE 1 END, D.Vou_type, D.Vou_no ROWS UNBOUNDED PRECEDING)
                FROM D),
          P AS (SELECT AccCode, Paid = SUM(Cr - Dr) FROM #lv WHERE Cr > Dr GROUP BY AccCode)
    SELECT  C.AccCode, Outstanding = C.Amount - x.Adj, Days = DATEDIFF(DAY, C.VouDate, @To)
    INTO    #la
    FROM    C
    LEFT JOIN P ON P.AccCode = C.AccCode
    CROSS APPLY (SELECT Paid = ISNULL(P.Paid, 0)) pp
    CROSS APPLY (SELECT Adj = CASE WHEN pp.Paid >= C.Cum            THEN C.Amount
                                   WHEN pp.Paid <= C.Cum - C.Amount THEN 0
                                   ELSE pp.Paid - (C.Cum - C.Amount) END) x;

    /* ===== Result 1 : vouchers ===== */
    SELECT  v.Vou_type, v.Vou_no, v.VouDate, v.Sales, v.CustKey, v.Code, v.CName, v.AreaCode,
            Area = ISNULL(n.Area, v.AreaCode), v.DMNo, v.Narration
    FROM    #v v
    LEFT JOIN #an n ON n.AreaCode = v.AreaCode
    ORDER BY v.VouDate, v.Vou_type, v.Vou_no;

    /* ===== Result 2 : feed customers, outstanding, salesperson ===== */
    SELECT  f.CustKey, f.Code, f.CName, f.Area, f.AreaCode,
            Outstanding = ISNULL(o.Outstanding, 0),
            B0 = ISNULL(o.B0, 0), B1 = ISNULL(o.B1, 0), B2 = ISNULL(o.B2, 0), B3 = ISNULL(o.B3, 0), B4 = ISNULL(o.B4, 0),
            MaxDays = ISNULL(o.MaxDays, 0),
            Salesperson = ISNULL(sp.Salesperson, 'Unassigned')
    FROM    #fc f
    LEFT JOIN (
        SELECT  AccCode,
                Outstanding = SUM(CASE WHEN Outstanding > 0 THEN Outstanding ELSE 0 END),
                B0 = SUM(CASE WHEN Days <= 30              AND Outstanding > 0 THEN Outstanding ELSE 0 END),
                B1 = SUM(CASE WHEN Days BETWEEN 31 AND 60  AND Outstanding > 0 THEN Outstanding ELSE 0 END),
                B2 = SUM(CASE WHEN Days BETWEEN 61 AND 90  AND Outstanding > 0 THEN Outstanding ELSE 0 END),
                B3 = SUM(CASE WHEN Days BETWEEN 91 AND 180 AND Outstanding > 0 THEN Outstanding ELSE 0 END),
                B4 = SUM(CASE WHEN Days > 180              AND Outstanding > 0 THEN Outstanding ELSE 0 END),
                MaxDays = MAX(CASE WHEN Outstanding > 0 THEN Days END)
        FROM #la GROUP BY AccCode
    ) o ON o.AccCode = f.Code
    OUTER APPLY (
        SELECT TOP (1) m.Salesperson
        FROM dbo.FeedSalesperson m
        WHERE (m.Code IS NOT NULL AND m.Code = f.Code)
           OR (m.Code IS NULL AND m.AreaCode = f.AreaCode)
        ORDER BY CASE WHEN m.Code IS NOT NULL THEN 0 ELSE 1 END, m.id
    ) sp;

    /* ===== Result 3 : info ===== */
    SELECT SalespersonRows = (SELECT COUNT(*) FROM dbo.FeedSalesperson), AsOf = @To;
END
GO

/* ---------------------------------------------------------------------
   Check (read-only): latest vouchers as the page sees them
     SELECT TOP (50) * FROM dbo.vw_FeedSaleVouchers ORDER BY VouDate DESC;
     -- total feed sales this FY, to compare with the SALE OF FEED ledger:
     SELECT SUM(Sales) FROM dbo.vw_FeedSaleVouchers;
   --------------------------------------------------------------------- */
