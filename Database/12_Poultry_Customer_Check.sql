/* =====================================================================
   Read-only: why is a customer missing from Poultry Outstanding?
   Changes nothing. Put the codes to check in @Codes and run it all.
   Each result answers one question - the first one that looks wrong
   is the cause.
   ===================================================================== */
DECLARE @Codes TABLE (AccCode varchar(50));
INSERT @Codes VALUES ('**CU3272'), ('**CU3278');

/* 1. Is the NEW version of file 10 installed? (should say NEW) */
SELECT  FillProc   = CASE WHEN OBJECT_DEFINITION(OBJECT_ID('dbo.usp_PoultryLedger_Fill')) LIKE '%vw_PoultryCustomers%'
                          THEN 'NEW' ELSE 'OLD - re-run 10_Poultry_Ledger_Outstanding.sql' END,
        CustView   = CASE WHEN OBJECT_ID('dbo.vw_PoultryCustomers') IS NULL THEN 'MISSING' ELSE 'ok' END,
        LedgerView = CASE WHEN OBJECT_ID('dbo.vw_FeedLedger') IS NULL THEN 'MISSING' ELSE 'ok' END,
        LedgerTable = OBJECT_DEFINITION(OBJECT_ID('dbo.vw_FeedLedger')),
        DatabaseName = DB_NAME();

/* 2. Group name exactly as stored (hidden spaces / characters show in the lengths) */
SELECT  a.account_code, a.group_name,
        NameLen = LEN(a.group_name), Bytes = DATALENGTH(a.group_name),
        InCustomerView = CASE WHEN EXISTS (SELECT 1 FROM dbo.vw_PoultryCustomers v WHERE v.AccCode = a.account_code) THEN 'yes' ELSE 'NO' END
FROM    dbo.ACC_HEAD_PHOE_2627 a
WHERE   a.account_code IN (SELECT AccCode FROM @Codes);

/* 3. Ledger rows the page reads for them (through the view) */
SELECT  l.Acc_head_code, Rows = COUNT(*), Dr = SUM(ISNULL(l.dramt, 0)), Cr = SUM(ISNULL(l.cramt, 0)),
        FirstDate = MIN(l.Vou_date), LastDate = MAX(l.Vou_date)
FROM    dbo.vw_FeedLedger l
WHERE   l.Acc_head_code IN (SELECT AccCode FROM @Codes)
GROUP BY l.Acc_head_code;

/* 4. What the page's customer procedure returns for each */
EXEC dbo.usp_PoultryOS_Customer @AccCode = '**CU3272';
EXEC dbo.usp_PoultryOS_Customer @AccCode = '**CU3278';
