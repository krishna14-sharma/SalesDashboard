/* =====================================================================
   Feed quantity check - run in SSMS and look at each result.
   Helps explain a quantity (KG / MT) that looks too high for the sales.
   Change the two dates below to the period you are checking.
   Read-only: changes nothing.
   ===================================================================== */
DECLARE @From date = '2026-04-01', @To date = '2026-11-16';

/* 1. Month-wise: sales, KG, tonnes and average rupees per KG.
      Feed is normally about Rs 30-45 per KG; a month far below that means
      too much quantity for its value. */
SELECT  Month = DATENAME(MONTH, MIN(DMDate)) + ' ' + CAST(YEAR(MIN(DMDate)) AS varchar(4)),
        Sales = SUM(Sales), QtyKg = SUM(QtyKg), Tonnes = CAST(SUM(QtyKg) / 1000 AS decimal(18, 2)),
        RsPerKg = CAST(SUM(Amount) / NULLIF(SUM(QtyKg), 0) AS decimal(18, 2))
FROM dbo.fn_Feed_Lines(@From, @To, NULL)
GROUP BY YEAR(DMDate), MONTH(DMDate)
ORDER BY YEAR(DMDate), MONTH(DMDate);

/* 2. DMs saved more than once (same DMNo + session + area).
      The review now counts each of these once; before, their lines counted twice. */
SELECT  h.DMNo, h.[session], h.AreaCode, Copies = COUNT(*), FirstDate = MIN(h.DMDate), LastDate = MAX(h.DMDate)
FROM dbo.AreaDMPoultry h
WHERE h.DMDate >= @From AND h.DMDate < DATEADD(DAY, 1, @To)
GROUP BY h.DMNo, h.[session], h.AreaCode
HAVING COUNT(*) > 1
ORDER BY Copies DESC, h.DMNo;

/* 3. Feed lines whose rate per KG looks wrong (below Rs 10 or above Rs 100 a KG).
      Typical cause: QtyKg holds bags or grams, or Amount is per bag while QtyKg is total KG. */
SELECT TOP (200)
        h.DMNo, DMDate = CAST(h.DMDate AS date), h.CName, d.Product, d.QtyNos, d.QtyKg, d.Rate, d.Amount,
        RsPerKg = CAST(d.Amount / NULLIF(d.QtyKg, 0) AS decimal(18, 2)),
        KgPerBag = CAST(d.QtyKg / NULLIF(d.QtyNos, 0) AS decimal(18, 2))
FROM dbo.AreaDMPoultry h
JOIN dbo.AreaDMPoultry_det d ON d.DMNo = h.DMNo AND d.[Session] = h.[session] AND d.AreaCode = h.AreaCode
WHERE h.DMDate >= @From AND h.DMDate < DATEADD(DAY, 1, @To)
  AND dbo.fn_Feed_IsFeed(d.Product, d.HsnCode) = 1
  AND d.QtyKg > 0
  AND (d.Amount / d.QtyKg < 10 OR d.Amount / d.QtyKg > 100)
ORDER BY d.QtyKg DESC;

/* 4. Bag size used in your data (KG per bag), to spot lines where QtyKg is not bags x bag size. */
SELECT  KgPerBag = CAST(d.QtyKg / NULLIF(d.QtyNos, 0) AS decimal(18, 2)), Lines = COUNT(*), QtyKg = SUM(d.QtyKg)
FROM dbo.AreaDMPoultry h
JOIN dbo.AreaDMPoultry_det d ON d.DMNo = h.DMNo AND d.[Session] = h.[session] AND d.AreaCode = h.AreaCode
WHERE h.DMDate >= @From AND h.DMDate < DATEADD(DAY, 1, @To)
  AND dbo.fn_Feed_IsFeed(d.Product, d.HsnCode) = 1 AND d.QtyNos > 0
GROUP BY CAST(d.QtyKg / NULLIF(d.QtyNos, 0) AS decimal(18, 2))
ORDER BY Lines DESC;
