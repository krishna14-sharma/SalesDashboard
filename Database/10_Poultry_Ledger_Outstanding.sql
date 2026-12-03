/* =====================================================================
   Poultry products customer outstanding from the PHOE accounts ledger
   (PoultryOutstanding.aspx)

   Why: AreaTrPoultry does not hold the feed payments, so dues worked out
   from it were far too high. This uses the accounts instead:
     dbo.vw_FeedLedger   -> VENTRY_PHOE_2627    (debits / credits)
     dbo.vw_FeedAccounts -> ACC_HEAD_PHOE_2627  (opening balance, name, city)
   Both views are created here if they don't exist yet (07_Feed_Review.sql makes them too).

   How it works (same as the chick pages and the feed review):
     - Customers  = sub-group FEED CUSTOMER of the CUSTOMER group in
       ACC_HEAD_PHOE_2627 (dbo.vw_PoultryCustomers), e.g. **CU2746.
     - Outstanding = opening (opening_dr - opening_cr) + ledger debits - ledger credits,
       up to the "as on" date  ->  matches the General Ledger "with opening" balance.
     - Credits are adjusted against the oldest debits first (opening first);
       what is left on each debit is aged from its voucher date.
     - Area filter = customers who have a DM in that AreaDMPoultry area.
   Safe to re-run. SQL Server 2012 or later.
   ===================================================================== */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

IF OBJECT_ID('dbo.usp_PoultryOS_Products', 'P') IS NOT NULL DROP PROCEDURE dbo.usp_PoultryOS_Products;
IF OBJECT_ID('dbo.usp_PoultryOS_Customer', 'P') IS NOT NULL DROP PROCEDURE dbo.usp_PoultryOS_Customer;
IF OBJECT_ID('dbo.usp_PoultryOS_Summary', 'P')  IS NOT NULL DROP PROCEDURE dbo.usp_PoultryOS_Summary;
IF OBJECT_ID('dbo.usp_PoultryLedger_Fill', 'P') IS NOT NULL DROP PROCEDURE dbo.usp_PoultryLedger_Fill;
IF OBJECT_ID('dbo.vw_PoultryCustomers', 'V')    IS NOT NULL DROP VIEW dbo.vw_PoultryCustomers;
GO

/* PHOE ledger views (also made by 07_Feed_Review.sql). Created here if
   missing, so this file works on its own. Change the table names each
   financial year (e.g. VENTRY_PHOE_2728 / ACC_HEAD_PHOE_2728). */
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
GO

/* ---------------------------------------------------------------------
   0. Which PHOE accounts are customers: group CUSTOMER, sub-group
      FEED CUSTOMER. Hatching-egg and other customers in the CUSTOMER
      group are left out, as are internal parties and other ledgers.
      EDIT HERE to add more sub-groups:
        AND UPPER(LTRIM(RTRIM(a.sub_group_name))) IN ('FEED CUSTOMER', '...')
      Change the table name each financial year, like vw_FeedAccounts.
   --------------------------------------------------------------------- */
CREATE VIEW dbo.vw_PoultryCustomers
AS
SELECT  AccCode   = a.account_code,
        AccName   = a.account_head_name,
        City      = a.city,
        AreaCode  = a.Area_code,
        OpeningDr = ISNULL(a.opening_dr, 0),
        OpeningCr = ISNULL(a.opening_cr, 0)
FROM    dbo.ACC_HEAD_PHOE_2627 a
WHERE   UPPER(LTRIM(RTRIM(a.group_name)))     = 'CUSTOMER'
  AND   UPPER(LTRIM(RTRIM(a.sub_group_name))) = 'FEED CUSTOMER';
GO

/* ---------------------------------------------------------------------
   1. Fill - the CALLER creates #cust, #doc and #credit; this fills them.
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.usp_PoultryLedger_Fill
    @AreaCode varchar(50)  = NULL,
    @AsOf     date,
    @AccCode  varchar(18)  = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Next datetime = DATEADD(DAY, 1, CAST(@AsOf AS datetime));

    /* customers = CUSTOMER group of the PHOE account master (same list as
       the trial balance "Customer" option); area = latest AreaDMPoultry area */
    ;WITH H AS (
        SELECT  Code = LTRIM(RTRIM(h.Code)), h.AreaCode, h.Area,
                rn = ROW_NUMBER() OVER (PARTITION BY LTRIM(RTRIM(h.Code)) ORDER BY h.DMDate DESC, h.id DESC)
        FROM    dbo.AreaDMPoultry h
        WHERE   ISNULL(LTRIM(RTRIM(h.Code)), '') <> ''
          AND  (h.DMDate IS NULL OR h.DMDate < @Next)
    ),
    LB AS (
        SELECT  Code = LTRIM(RTRIM(x.Code)), LastBill = CAST(MAX(x.DMDate) AS date)
        FROM    dbo.AreaDMPoultry x
        WHERE   x.DMDate < @Next
        GROUP BY LTRIM(RTRIM(x.Code))
    ),
    /* customers with no DM yet (e.g. advance only): take the DM area most
       used by other customers with the same area code (or city) in the
       account master, since those codes differ from the DM area codes */
    K AS (
        SELECT  a.AccCode, MKey = UPPER(LTRIM(RTRIM(COALESCE(NULLIF(a.AreaCode, ''), a.City, ''))))
        FROM    dbo.vw_PoultryCustomers a
    ),
    AM AS (
        SELECT  K.MKey, H.AreaCode, Area = MAX(H.Area),
                rk = ROW_NUMBER() OVER (PARTITION BY K.MKey ORDER BY COUNT(*) DESC, H.AreaCode)
        FROM    K
        JOIN    H ON H.Code = K.AccCode AND H.rn = 1
        WHERE   K.MKey <> '' AND ISNULL(H.AreaCode, '') <> ''
        GROUP BY K.MKey, H.AreaCode
    ),
    X AS (
        SELECT  a.AccCode, a.AccName, a.City, LB.LastBill,
                AreaCode = COALESCE(NULLIF(H.AreaCode, ''), AM.AreaCode, a.AreaCode, ''),
                Area     = COALESCE(NULLIF(H.Area, ''), AM.Area, a.City, '')
        FROM    dbo.vw_PoultryCustomers a
        JOIN    K ON K.AccCode = a.AccCode
        LEFT JOIN H  ON H.Code = a.AccCode AND H.rn = 1
        LEFT JOIN AM ON AM.MKey = K.MKey AND AM.rk = 1
        LEFT JOIN LB ON LB.Code = a.AccCode
    )
    INSERT  #cust (AccCode, AccName, Area, AreaCode, City, LastBill)
    SELECT  X.AccCode, ISNULL(X.AccName, ''), X.Area, X.AreaCode, ISNULL(X.City, ''), X.LastBill
    FROM    X
    WHERE  (@AccCode  IS NULL OR X.AccCode  = @AccCode)
      AND  (@AreaCode IS NULL OR X.AreaCode = @AreaCode);

    /* first day of the ledger's financial year (1 April) */
    DECLARE @FYStart date = (SELECT MIN(Vou_date) FROM dbo.vw_FeedLedger);
    SET @FYStart = ISNULL(@FYStart, @AsOf);
    SET @FYStart = DATEFROMPARTS(YEAR(@FYStart) - CASE WHEN MONTH(@FYStart) < 4 THEN 1 ELSE 0 END, 4, 1);

    /* ledger, one row per voucher */
    SELECT  AccCode   = l.Acc_head_code, l.Vou_type, l.Vou_no,
            VouDate   = CAST(MIN(l.Vou_date) AS date),
            Dr        = SUM(ISNULL(l.dramt, 0)),
            Cr        = SUM(ISNULL(l.cramt, 0)),
            PayMode   = MAX(ISNULL(l.Pay_mode, '')),
            ChequeNo  = MAX(ISNULL(l.Cheque_no, '')),
            Narration = MAX(LEFT(ISNULL(l.Narration, ''), 200))
    INTO    #d
    FROM    dbo.vw_FeedLedger l
    JOIN    #cust c ON c.AccCode = l.Acc_head_code
    WHERE   l.Vou_date < @Next
    GROUP BY l.Acc_head_code, l.Vou_type, l.Vou_no;

    /* opening balance from the account master, as the oldest entry */
    INSERT  #d (AccCode, Vou_type, Vou_no, VouDate, Dr, Cr, PayMode, ChequeNo, Narration)
    SELECT  a.AccCode, 'Opening', 'Balance b/f', @FYStart, a.OpeningDr, a.OpeningCr, '', '', 'Opening balance'
    FROM    dbo.vw_FeedAccounts a
    JOIN    #cust c ON c.AccCode = a.AccCode
    WHERE   a.OpeningDr <> a.OpeningCr AND @FYStart <= @AsOf;

    /* leave out accounts with no opening and no entries (not in the trial either) */
    DELETE c FROM #cust c WHERE NOT EXISTS (SELECT 1 FROM #d d WHERE d.AccCode = c.AccCode);

    /* credits */
    INSERT  #credit (AccCode, VouDate, Vou_type, Vou_no, PayMode, ChequeNo, Narration, Amount)
    SELECT  AccCode, VouDate, Vou_type, Vou_no, PayMode, ChequeNo, Narration, Cr - Dr
    FROM    #d WHERE Cr > Dr;

    /* debits, oldest first; credits adjusted against them */
    ;WITH D AS (SELECT AccCode, Vou_type, Vou_no, VouDate, Narration, Amount = Dr - Cr FROM #d WHERE Dr > Cr),
          C AS (SELECT D.*, Cum = SUM(D.Amount) OVER (PARTITION BY D.AccCode
                        ORDER BY D.VouDate, CASE WHEN D.Vou_type = 'Opening' THEN 0 ELSE 1 END, D.Vou_type, D.Vou_no ROWS UNBOUNDED PRECEDING)
                FROM D),
          P AS (SELECT AccCode, Paid = SUM(Amount) FROM #credit GROUP BY AccCode)
    INSERT  #doc (AccCode, Vou_type, Vou_no, VouDate, Narration, Amount, Adjusted, Outstanding, Days, Bucket)
    SELECT  C.AccCode, C.Vou_type, C.Vou_no, C.VouDate, C.Narration, C.Amount, a.Adj, C.Amount - a.Adj, dd.Days,
            CASE WHEN dd.Days <= 30 THEN 0 WHEN dd.Days <= 60 THEN 1 WHEN dd.Days <= 90 THEN 2 WHEN dd.Days <= 180 THEN 3 ELSE 4 END
    FROM    C
    LEFT JOIN P ON P.AccCode = C.AccCode
    CROSS APPLY (SELECT Paid = ISNULL(P.Paid, 0)) pp
    CROSS APPLY (SELECT Adj = CAST(CASE WHEN pp.Paid >= C.Cum            THEN C.Amount
                                        WHEN pp.Paid <= C.Cum - C.Amount THEN 0
                                        ELSE pp.Paid - (C.Cum - C.Amount) END AS decimal(18, 2))) a
    CROSS APPLY (SELECT Days = DATEDIFF(DAY, C.VouDate, @AsOf)) dd;
END
GO

/* ---------------------------------------------------------------------
   2. Summary : KPIs, customers, area-wise
      (same columns as usp_CustOS_Summary, so the page layout is unchanged)
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.usp_PoultryOS_Summary
    @AreaCode varchar(50) = NULL,
    @AsOf     date        = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @AreaCode = NULLIF(LTRIM(RTRIM(@AreaCode)), '');
    SET @AsOf     = ISNULL(@AsOf, CAST(GETDATE() AS date));

    CREATE TABLE #cust (AccCode varchar(50), AccName varchar(180), Area varchar(50), AreaCode varchar(50), City varchar(30), LastBill date);
    CREATE TABLE #doc (AccCode varchar(50), Vou_type varchar(50), Vou_no varchar(50), VouDate date, Narration varchar(200),
        Amount decimal(18, 2), Adjusted decimal(18, 2), Outstanding decimal(18, 2), Days int, Bucket int);
    CREATE TABLE #credit (AccCode varchar(50), VouDate date, Vou_type varchar(50), Vou_no varchar(50), PayMode varchar(20),
        ChequeNo varchar(15), Narration varchar(200), Amount decimal(18, 2));

    EXEC dbo.usp_PoultryLedger_Fill @AreaCode = @AreaCode, @AsOf = @AsOf, @AccCode = NULL;

    ;WITH B AS (
        SELECT  AccCode, Bills = COUNT(*), Billed = SUM(Amount), Outstanding = SUM(Outstanding),
                B0 = SUM(CASE WHEN Bucket = 0 THEN Outstanding ELSE 0 END), B1 = SUM(CASE WHEN Bucket = 1 THEN Outstanding ELSE 0 END),
                B2 = SUM(CASE WHEN Bucket = 2 THEN Outstanding ELSE 0 END), B3 = SUM(CASE WHEN Bucket = 3 THEN Outstanding ELSE 0 END),
                B4 = SUM(CASE WHEN Bucket = 4 THEN Outstanding ELSE 0 END),
                OpenBills = SUM(CASE WHEN Outstanding > 0 THEN 1 ELSE 0 END),
                OldestDue = MIN(CASE WHEN Outstanding > 0 THEN VouDate END),
                MaxDays   = MAX(CASE WHEN Outstanding > 0 THEN Days END),
                DueDays   = SUM(CASE WHEN Outstanding > 0 THEN Outstanding * Days ELSE 0 END)
        FROM #doc GROUP BY AccCode
    ),
    R  AS (SELECT AccCode, Received = SUM(Amount), LastPayDate = MAX(VouDate) FROM #credit GROUP BY AccCode),
    LP AS (SELECT AccCode, LastPayAmt = SUM(Amount) FROM (
               SELECT AccCode, Amount, rk = DENSE_RANK() OVER (PARTITION BY AccCode ORDER BY VouDate DESC) FROM #credit) x
           WHERE rk = 1 GROUP BY AccCode)
    SELECT  CustKey = c.AccCode, Code = c.AccCode, CName = c.AccName,
            Area = c.Area, AreaCode = c.AreaCode,
            Bills = ISNULL(B.Bills, 0), Billed = ISNULL(B.Billed, 0), Received = ISNULL(R.Received, 0),
            Outstanding = ISNULL(B.Outstanding, 0),
            Advance    = CASE WHEN ISNULL(R.Received, 0) > ISNULL(B.Billed, 0) THEN R.Received - ISNULL(B.Billed, 0) ELSE 0 END,
            NetBalance = ISNULL(B.Billed, 0) - ISNULL(R.Received, 0),
            B0 = ISNULL(B.B0, 0), B1 = ISNULL(B.B1, 0), B2 = ISNULL(B.B2, 0), B3 = ISNULL(B.B3, 0), B4 = ISNULL(B.B4, 0),
            OpenBills = ISNULL(B.OpenBills, 0), B.OldestDue, MaxDays = ISNULL(B.MaxDays, 0),
            AvgDays = CASE WHEN ISNULL(B.Outstanding, 0) > 0 THEN B.DueDays / B.Outstanding ELSE 0 END,
            DueDays = ISNULL(B.DueDays, 0),
            LastBillDate = c.LastBill, R.LastPayDate, LastPayAmt = ISNULL(LP.LastPayAmt, 0), City = c.City
    INTO    #c
    FROM #cust c
    LEFT JOIN B  ON B.AccCode  = c.AccCode
    LEFT JOIN R  ON R.AccCode  = c.AccCode
    LEFT JOIN LP ON LP.AccCode = c.AccCode;

    /* ===== Result 1 : KPIs ===== */
    SELECT  Billed = ISNULL(SUM(Billed), 0), Received = ISNULL(SUM(Received), 0),
            Outstanding = ISNULL(SUM(Outstanding), 0), Advance = ISNULL(SUM(Advance), 0),
            NetReceivable = ISNULL(SUM(Outstanding), 0) - ISNULL(SUM(Advance), 0),
            B0 = ISNULL(SUM(B0), 0), B1 = ISNULL(SUM(B1), 0), B2 = ISNULL(SUM(B2), 0), B3 = ISNULL(SUM(B3), 0), B4 = ISNULL(SUM(B4), 0),
            C0 = SUM(CASE WHEN B0 > 0 THEN 1 ELSE 0 END), C1 = SUM(CASE WHEN B1 > 0 THEN 1 ELSE 0 END), C2 = SUM(CASE WHEN B2 > 0 THEN 1 ELSE 0 END),
            C3 = SUM(CASE WHEN B3 > 0 THEN 1 ELSE 0 END), C4 = SUM(CASE WHEN B4 > 0 THEN 1 ELSE 0 END),
            Customers = COUNT(*), CustomersWithDue = SUM(CASE WHEN Outstanding > 0 THEN 1 ELSE 0 END),
            CustomersWithAdv = SUM(CASE WHEN Advance > 0 THEN 1 ELSE 0 END),
            OpenBills = ISNULL(SUM(OpenBills), 0),
            AvgDays = CASE WHEN SUM(Outstanding) > 0 THEN SUM(DueDays) / SUM(Outstanding) ELSE 0 END,
            CollectionPct = CASE WHEN SUM(Billed) > 0 THEN SUM(Received) * 100.0 / SUM(Billed) ELSE 0 END,
            AsOf = @AsOf, ServerTime = GETDATE()
    FROM #c;

    /* ===== Result 2 : customers ===== */
    SELECT * FROM #c ORDER BY Outstanding DESC, Advance DESC, CName;

    /* ===== Result 3 : area-wise ===== */
    SELECT  AreaCode = ISNULL(NULLIF(AreaCode, ''), '-'), Area = MAX(Area),
            Customers = COUNT(*), WithDue = SUM(CASE WHEN Outstanding > 0 THEN 1 ELSE 0 END),
            Billed = SUM(Billed), Received = SUM(Received), Outstanding = SUM(Outstanding), Advance = SUM(Advance),
            B0 = SUM(B0), B1 = SUM(B1), B2 = SUM(B2), B3 = SUM(B3), B4 = SUM(B4)
    FROM #c
    GROUP BY ISNULL(NULLIF(AreaCode, ''), '-')
    ORDER BY SUM(Outstanding) DESC;
END
GO

/* ---------------------------------------------------------------------
   3. One customer : ledger debits (with narration), credits
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.usp_PoultryOS_Customer
    @AccCode varchar(50),
    @AsOf    date = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @AsOf = ISNULL(@AsOf, CAST(GETDATE() AS date));

    CREATE TABLE #cust (AccCode varchar(50), AccName varchar(180), Area varchar(50), AreaCode varchar(50), City varchar(30), LastBill date);
    CREATE TABLE #doc (AccCode varchar(50), Vou_type varchar(50), Vou_no varchar(50), VouDate date, Narration varchar(200),
        Amount decimal(18, 2), Adjusted decimal(18, 2), Outstanding decimal(18, 2), Days int, Bucket int);
    CREATE TABLE #credit (AccCode varchar(50), VouDate date, Vou_type varchar(50), Vou_no varchar(50), PayMode varchar(20),
        ChequeNo varchar(15), Narration varchar(200), Amount decimal(18, 2));

    EXEC dbo.usp_PoultryLedger_Fill @AreaCode = NULL, @AsOf = @AsOf, @AccCode = @AccCode;

    DECLARE @Area varchar(50) = (SELECT TOP (1) Area FROM #cust);

    /* ===== Result 1 : debits (bills, opening, journals) ===== */
    SELECT  BillKey   = Vou_type + '|' + Vou_no,
            DMNo      = CASE WHEN Vou_type = 'Opening' THEN 'Opening balance' ELSE Vou_type + ' ' + Vou_no END,
            BillDate  = VouDate, DMDate = VouDate,
            [Session] = Vou_type + ' ' + Vou_no,
            Area = @Area, AreaCode = '', Code = @AccCode, CName = '',
            Taxable = Amount, Tax = CAST(0 AS decimal(18, 2)), Insurance = CAST(0 AS decimal(18, 2)), Tcs = CAST(0 AS decimal(18, 2)),
            Amount, QtyNos = CAST(0 AS decimal(18, 2)), QtyKg = CAST(0 AS decimal(18, 2)), VehNo = '', DriverName = '',
            Remarks = Narration, Adjusted, Outstanding, Days, Bucket
    FROM #doc
    ORDER BY VouDate DESC, Vou_no DESC;

    /* ===== Result 2 : bill lines - none (the ledger narration describes each bill) ===== */
    SELECT TOP (0) BillKey = CAST('' AS varchar(80)), LineId = 0, Particulars = '', HsnCode = '', QtyNos = CAST(0 AS decimal(18, 2)),
           Mortality = CAST(0 AS decimal(18, 2)), NetQty = CAST(0 AS decimal(18, 2)), QtyKg = CAST(0 AS decimal(18, 2)), Rate = CAST(0 AS decimal(18, 2)),
           Amount = CAST(0 AS decimal(18, 2)), TaxType = '', TaxPer = CAST(0 AS decimal(6, 2)), TaxValue = CAST(0 AS decimal(18, 2)),
           HatchDate = CAST(NULL AS date), Hatchery = '';

    /* ===== Result 3 : credits (receipts, credit notes ...) ===== */
    SELECT  PayKey = Vou_type + '|' + Vou_no, TRNo = Vou_type + ' ' + Vou_no, TrDate = VouDate,
            [Session] = '', AreaCode = '', Area = @Area,
            PayMode = ISNULL(NULLIF(PayMode, ''), '-'), PayType = Vou_type, DD_No = ChequeNo, Bank_det = '', BankDate = NULL,
            Amount, IsAuth = 1, Remarks = Narration
    FROM #credit
    ORDER BY VouDate DESC, Vou_no DESC;
END
GO

/* ---------------------------------------------------------------------
   4. Product-wise - not available from the ledger (no product per voucher).
      Returns empty result sets; the page hides the product section.
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.usp_PoultryOS_Products
    @AreaCode varchar(50) = NULL,
    @AsOf     date        = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT TOP (0) Product = '', Customers = 0, WithDue = 0, Bills = 0, Qty = CAST(0 AS decimal(18, 2)), QtyKg = CAST(0 AS decimal(18, 2)),
           Sales = CAST(0 AS decimal(18, 2)), AvgRate = CAST(0 AS decimal(18, 2)), Outstanding = CAST(0 AS decimal(18, 2)),
           B0 = CAST(0 AS decimal(18, 2)), B1 = CAST(0 AS decimal(18, 2)), B2 = CAST(0 AS decimal(18, 2)), B3 = CAST(0 AS decimal(18, 2)), B4 = CAST(0 AS decimal(18, 2)),
           LastSaleDate = CAST(NULL AS date);
    SELECT TOP (0) Product = '', CustKey = '', Code = '', CName = '', Area = '', Qty = CAST(0 AS decimal(18, 2)), QtyKg = CAST(0 AS decimal(18, 2)),
           Sales = CAST(0 AS decimal(18, 2)), Outstanding = CAST(0 AS decimal(18, 2)),
           B0 = CAST(0 AS decimal(18, 2)), B1 = CAST(0 AS decimal(18, 2)), B2 = CAST(0 AS decimal(18, 2)), B3 = CAST(0 AS decimal(18, 2)), B4 = CAST(0 AS decimal(18, 2)),
           MaxDays = 0, OldestDue = CAST(NULL AS date);
END
GO

/* ---------------------------------------------------------------------
   5. Check one customer against the General Ledger report
      EXEC dbo.usp_PoultryOS_Customer @AccCode = '**CU2746', @AsOf = '2026-12-02';
      -> the Outstanding column summed should equal the ledger BALANCE
         (e.g. Royal Poultry Farm-Raipur: 57,73,103.00 Dr on 02-12-2026).
   --------------------------------------------------------------------- */
