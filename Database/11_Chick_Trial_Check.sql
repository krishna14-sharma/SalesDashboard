/* =====================================================================
   Read-only check: chick outstanding vs. the Trial Balance
   (Trial as on <date>, Customer, With opening, Dr & Cr).
   Changes nothing. Run after 08_Chick_Type_Outstanding.sql.
   ===================================================================== */
DECLARE @AsOf date = CAST(GETDATE() AS date);     -- same date as the trial
DECLARE @Next datetime = DATEADD(DAY, 1, CAST(@AsOf AS datetime));

/* 1. Trial balance straight from the ledger, CUSTOMER group.
      Should equal the trial footer: accounts, Total Dr, Total Cr, Net. */
;WITH B AS (
    SELECT  a.AccCode,
            Bal = a.OpeningDr - a.OpeningCr
                + ISNULL((SELECT SUM(ISNULL(l.dramt, 0) - ISNULL(l.cramt, 0))
                          FROM dbo.vw_ChickLedger l
                          WHERE l.Acc_head_code = a.AccCode AND l.Vou_date < @Next), 0)
    FROM    dbo.vw_ChickCustomers a
)
SELECT  Accounts = SUM(CASE WHEN Bal <> 0 THEN 1 ELSE 0 END),
        TotalDr  = SUM(CASE WHEN Bal > 0 THEN Bal ELSE 0 END),     -- dashboard "Total outstanding"
        TotalCr  = SUM(CASE WHEN Bal < 0 THEN -Bal ELSE 0 END),    -- dashboard "Advance / credit"
        Net      = SUM(Bal)
FROM    B;

/* 2. What the page now shows (KPI row). Outstanding / Advance must
      equal TotalDr / TotalCr above. */
EXEC dbo.usp_ChickOS_Summary @Station = NULL, @AsOf = @AsOf;

/* 3. Why the old figures were wrong: account groups of the codes on
      chick bills in PrintData. Anything other than CUSTOMER was being
      counted before (internal parties, sales or other ledgers). */
SELECT  GroupName = ISNULL(a.GroupName, '(not in account master)'),
        Accounts  = COUNT(DISTINCT b.AccCode)
FROM    dbo.vw_ChickBillLines b
LEFT JOIN dbo.vw_ChickAccounts a ON a.AccCode = b.AccCode
GROUP BY ISNULL(a.GroupName, '(not in account master)')
ORDER BY 2 DESC;

/* =====================================================================
   Same check for Poultry Outstanding (PHOE trial balance, sub-group FEED CUSTOMER).
   Run after 10_Poultry_Ledger_Outstanding.sql.
   ===================================================================== */
;WITH B AS (
    SELECT  a.AccCode,
            Bal = a.OpeningDr - a.OpeningCr
                + ISNULL((SELECT SUM(ISNULL(l.dramt, 0) - ISNULL(l.cramt, 0))
                          FROM dbo.vw_FeedLedger l
                          WHERE l.Acc_head_code = a.AccCode AND l.Vou_date < @Next), 0)
    FROM    dbo.vw_PoultryCustomers a
)
SELECT  Accounts = SUM(CASE WHEN Bal <> 0 THEN 1 ELSE 0 END),
        TotalDr  = SUM(CASE WHEN Bal > 0 THEN Bal ELSE 0 END),     -- page "Total outstanding"
        TotalCr  = SUM(CASE WHEN Bal < 0 THEN -Bal ELSE 0 END),    -- page "Advance / credit"
        Net      = SUM(Bal)
FROM    B;

EXEC dbo.usp_PoultryOS_Summary @AreaCode = NULL, @AsOf = @AsOf;
