using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Globalization;
using System.Linq;
using System.Text.RegularExpressions;

/// <summary>
/// Feed Sale Review (FeedReview.aspx).
/// Source: the PHOE accounts ledger - SQL: Database/13_Feed_Review_Ledger.sql
///   - sales value per voucher = SALE OF FEED ledger credit (from SQL)
///   - products, KG, bags and rate are read here from the narration
///   - outstanding per customer = PHOE ledger balance (from SQL)
/// The page gets the same 7 result sets as before: kpi, monthly, groups,
/// products, salespeople, customers, custMonths.
/// </summary>
public static class FeedReviewService
{
    private static readonly HashSet<string> Groups =
        new HashSet<string>(StringComparer.OrdinalIgnoreCase) { "Broiler", "Layer", "Sonali", "Other" };

    public const string Unread = "(product not in narration)";

    public static object GetFilters()
    {
        try
        {
            using (var cn = new SqlConnection(DashboardRepository.ConnectionString))
            using (var cmd = new SqlCommand("dbo.usp_FeedReview_Filters", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 120 })
            {
                cn.Open();
                using (var rd = cmd.ExecuteReader())
                {
                    var areas = DashboardRepository.ReadRows(rd);
                    rd.NextResult();
                    var dates = DashboardRepository.ReadRows(rd);
                    return new
                    {
                        ok = true,
                        data = new Dictionary<string, object>
                        {
                            { "areas", areas },
                            { "dates", dates.Count > 0 ? dates[0] : new Dictionary<string, object>() }
                        }
                    };
                }
            }
        }
        catch (Exception ex) { return Fail("GetFilters", ex, "Could not load filters. Please check the database connection."); }
    }

    public static object GetReview(string fromDate, string toDate, string areaCode, string feedGroup)
    {
        try
        {
            DateTime? from = ParseDate(fromDate), to = ParseDate(toDate);
            if (!to.HasValue) to = DateTime.Today;
            if (from.HasValue && from.Value > to.Value) { var t = from; from = to; to = t; }

            var sets = BuildSets(from, to.Value, areaCode, feedGroup);
            string[] names = { "kpi", "monthly", "groups", "products", "salespeople", "customers", "custMonths" };
            var result = new Dictionary<string, object>();
            for (int i = 0; i < names.Length; i++) result[names[i]] = sets[i];
            result["kpi"] = sets[0].Count > 0 ? sets[0][0] : new Dictionary<string, object>();
            result["generatedAt"] = DateTime.Now.ToString("dd-MM-yyyy HH:mm", CultureInfo.InvariantCulture);
            return new { ok = true, data = result };
        }
        catch (Exception ex) { return Fail("GetReview", ex, "Could not load the feed review. Please try again."); }
    }

    // ------------------------------------------------------------------ data

    /// <summary>Loads the ledger data and builds the 7 result sets (also used by the assistant).</summary>
    public static List<List<Dictionary<string, object>>> BuildSets(DateTime? from, DateTime to, string areaCode, string feedGroup)
    {
        if (!from.HasValue) from = new DateTime(to.Month < 4 ? to.Year - 1 : to.Year, 4, 1);
        if (string.IsNullOrWhiteSpace(feedGroup) || !Groups.Contains(feedGroup.Trim())) feedGroup = null;
        else feedGroup = Groups.First(g => g.Equals(feedGroup.Trim(), StringComparison.OrdinalIgnoreCase));

        List<Dictionary<string, object>> vouchers, customers, info;
        using (var cn = new SqlConnection(DashboardRepository.ConnectionString))
        using (var cmd = new SqlCommand("dbo.usp_FeedReview_Ledger", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 180 })
        {
            cmd.Parameters.Add("@To", SqlDbType.Date).Value = to;
            DashboardRepository.AddVarChar(cmd, "@AreaCode", 50, areaCode);
            cn.Open();
            using (var rd = cmd.ExecuteReader())
            {
                vouchers = DashboardRepository.ReadRows(rd);
                rd.NextResult(); customers = DashboardRepository.ReadRows(rd);
                rd.NextResult(); info = DashboardRepository.ReadRows(rd);
            }
        }
        return Build(vouchers, customers, info.Count > 0 ? info[0] : new Dictionary<string, object>(), from.Value, to, feedGroup);
    }

    /// <summary>One product line of a voucher, with its share of the voucher's sales value.</summary>
    public class Line
    {
        public string CustKey, Product, Grp, VouKey;
        public DateTime Date, Month;
        public decimal Sales, QtyKg, QtyNos;
    }

    public static List<List<Dictionary<string, object>>> Build(List<Dictionary<string, object>> vouchers,
        List<Dictionary<string, object>> customers, Dictionary<string, object> info, DateTime from, DateTime to, string feedGroup)
    {
        // narration -> product lines; the voucher's sales value is split by kg x rate
        var all = new List<Line>();
        foreach (var v in vouchers)
        {
            DateTime d;
            if (!DateTime.TryParseExact(Str(v, "VouDate"), "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out d)) continue;
            decimal sales = Dec(v, "Sales");
            var items = FeedNarration.Parse(Str(v, "Narration"));
            decimal wVal = items.Sum(i => i.Kg * i.Rate), wKg = items.Sum(i => i.Kg);
            string key = Str(v, "Vou_type") + "|" + Str(v, "Vou_no");
            var month = new DateTime(d.Year, d.Month, 1);
            if (items.Count == 0)
            {
                all.Add(new Line { CustKey = Str(v, "CustKey"), Product = Unread, Grp = "Other", VouKey = key, Date = d, Month = month, Sales = sales });
                continue;
            }
            decimal given = 0;
            for (int i = 0; i < items.Count; i++)
            {
                var it = items[i];
                decimal share = wVal > 0 ? it.Kg * it.Rate / wVal : wKg > 0 ? it.Kg / wKg : 1m / items.Count;
                decimal s = i == items.Count - 1 ? sales - given : Math.Round(sales * share, 2);
                given += s;
                // a return (negative value) takes away its quantity too
                decimal sign = sales < 0 ? -1 : 1;
                all.Add(new Line { CustKey = Str(v, "CustKey"), Product = it.Product, Grp = FeedNarration.Group(it.Product),
                                   VouKey = key, Date = d, Month = month, Sales = s, QtyKg = sign * it.Kg, QtyNos = sign * it.Nos });
            }
        }

        var inGroup = all.Where(l => feedGroup == null || l.Grp == feedGroup).ToList();
        var f = inGroup.Where(l => l.Date >= from && l.Date <= to).ToList();
        var last = inGroup.GroupBy(l => l.CustKey).ToDictionary(g => g.Key, g => g.Max(l => l.Date));

        // customers: sales in the period, or outstanding
        var custRows = new List<Dictionary<string, object>>();
        var byCust = f.GroupBy(l => l.CustKey).ToDictionary(g => g.Key, g => g.ToList());
        foreach (var c in customers)
        {
            string ck = Str(c, "CustKey");
            List<Line> ls;
            byCust.TryGetValue(ck, out ls);
            decimal os = Dec(c, "Outstanding");
            if ((ls == null || ls.Count == 0) && os <= 0) continue;
            ls = ls ?? new List<Line>();
            DateTime lf;
            var r = new Dictionary<string, object>();
            r["CustKey"] = ck; r["Code"] = Str(c, "Code"); r["CName"] = Str(c, "CName"); r["Area"] = Str(c, "Area"); r["AreaCode"] = Str(c, "AreaCode");
            r["Sales"] = ls.Sum(l => l.Sales); r["QtyKg"] = ls.Sum(l => l.QtyKg); r["QtyNos"] = ls.Sum(l => l.QtyNos);
            r["DMs"] = ls.Select(l => l.VouKey).Distinct().Count();
            r["Months"] = ls.Select(l => l.Month).Distinct().Count();
            r["FirstDate"] = ls.Count > 0 ? (object)Ymd(ls.Min(l => l.Date)) : null;
            r["LastDate"] = ls.Count > 0 ? (object)Ymd(ls.Max(l => l.Date)) : null;
            r["LastFeedDate"] = last.TryGetValue(ck, out lf) ? (object)Ymd(lf) : null;
            r["Outstanding"] = os;
            r["B0"] = Dec(c, "B0"); r["B1"] = Dec(c, "B1"); r["B2"] = Dec(c, "B2"); r["B3"] = Dec(c, "B3"); r["B4"] = Dec(c, "B4");
            r["MaxDays"] = Dec(c, "MaxDays");
            r["Salesperson"] = Str(c, "Salesperson") == "" ? "Unassigned" : Str(c, "Salesperson");
            custRows.Add(r);
        }
        custRows = custRows.OrderByDescending(r => (decimal)r["Sales"]).ThenByDescending(r => (decimal)r["Outstanding"]).ToList();

        // 1. kpi
        decimal totQty = f.Sum(l => l.QtyKg);
        var kpi = new Dictionary<string, object>();
        kpi["Sales"] = f.Sum(l => l.Sales);
        kpi["QtyKg"] = totQty;
        kpi["QtyNos"] = f.Sum(l => l.QtyNos);
        kpi["Customers"] = f.Select(l => l.CustKey).Distinct().Count();
        kpi["DMs"] = f.Select(l => l.VouKey).Distinct().Count();
        kpi["Products"] = f.Select(l => l.Product).Distinct().Count();
        kpi["DataFrom"] = f.Count > 0 ? (object)Ymd(f.Min(l => l.Date)) : null;
        kpi["DataTo"] = f.Count > 0 ? (object)Ymd(f.Max(l => l.Date)) : null;
        kpi["Top10QtyShare"] = totQty > 0 ? Math.Round(custRows.Select(r => (decimal)r["QtyKg"]).OrderByDescending(q => q).Take(10).Sum() * 100m / totQty, 2) : 0m;
        kpi["Outstanding"] = custRows.Sum(r => (decimal)r["Outstanding"]);
        kpi["CustomersWithDue"] = custRows.Count(r => (decimal)r["Outstanding"] > 0);
        kpi["SalespersonRows"] = Dec(info, "SalespersonRows");
        kpi["PeriodFrom"] = Ymd(from);
        kpi["PeriodTo"] = Ymd(to);
        kpi["UnreadSales"] = f.Where(l => l.Product == Unread).Sum(l => l.Sales);

        // 2. monthly
        var monthly = f.GroupBy(l => l.Month).OrderBy(g => g.Key).Select(g => Row(
            "MonthStart", Ymd(g.Key), "Sales", g.Sum(l => l.Sales), "QtyKg", g.Sum(l => l.QtyKg),
            "Customers", g.Select(l => l.CustKey).Distinct().Count(), "DMs", g.Select(l => l.VouKey).Distinct().Count())).ToList();

        // 3. groups
        var groups = f.GroupBy(l => l.Grp).OrderByDescending(g => g.Sum(l => l.Sales)).Select(g => Row(
            "Grp", g.Key, "Sales", g.Sum(l => l.Sales), "QtyKg", g.Sum(l => l.QtyKg),
            "Customers", g.Select(l => l.CustKey).Distinct().Count())).ToList();

        // 4. products
        var products = f.GroupBy(l => l.Product).OrderByDescending(g => g.Sum(l => l.Sales)).Select(g =>
        {
            decimal kg = g.Sum(l => l.QtyKg), s = g.Sum(l => l.Sales);
            return Row("Product", g.Key, "Grp", g.First().Grp, "Sales", s, "QtyKg", kg, "QtyNos", g.Sum(l => l.QtyNos),
                       "AvgRate", kg > 0 ? Math.Round(s / kg, 2) : 0m, "Customers", g.Select(l => l.CustKey).Distinct().Count());
        }).ToList();

        // 5. salespeople
        var salespeople = custRows.GroupBy(r => (string)r["Salesperson"]).OrderByDescending(g => g.Sum(r => (decimal)r["Sales"])).Select(g => Row(
            "Salesperson", g.Key, "Sales", g.Sum(r => (decimal)r["Sales"]), "QtyKg", g.Sum(r => (decimal)r["QtyKg"]),
            "Customers", g.Count(r => (decimal)r["Sales"] > 0), "Outstanding", g.Sum(r => (decimal)r["Outstanding"]),
            "CustomersWithDue", g.Count(r => (decimal)r["Outstanding"] > 0))).ToList();

        // 7. month x customer
        var custMonths = f.GroupBy(l => new { l.CustKey, l.Month }).Select(g => Row(
            "CustKey", g.Key.CustKey, "MonthStart", Ymd(g.Key.Month), "Sales", g.Sum(l => l.Sales), "QtyKg", g.Sum(l => l.QtyKg))).ToList();

        return new List<List<Dictionary<string, object>>>
        {
            new List<Dictionary<string, object>> { kpi }, monthly, groups, products, salespeople, custRows, custMonths
        };
    }

    // ------------------------------------------------------------------ helpers

    private static Dictionary<string, object> Row(params object[] kv)
    {
        var d = new Dictionary<string, object>();
        for (int i = 0; i + 1 < kv.Length; i += 2) d[(string)kv[i]] = kv[i + 1];
        return d;
    }

    private static string Ymd(DateTime d) { return d.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture); }

    private static string Str(Dictionary<string, object> r, string k)
    {
        object v;
        return r != null && r.TryGetValue(k, out v) && v != null ? Convert.ToString(v, CultureInfo.InvariantCulture) : "";
    }

    private static decimal Dec(Dictionary<string, object> r, string k)
    {
        object v;
        if (r == null || !r.TryGetValue(k, out v) || v == null) return 0;
        try { return Convert.ToDecimal(v, CultureInfo.InvariantCulture); } catch { return 0; }
    }

    private static DateTime? ParseDate(string value)
    {
        DateTime d;
        if (!string.IsNullOrWhiteSpace(value) &&
            DateTime.TryParseExact(value.Trim(), "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out d))
            return d;
        return null;
    }

    private static object Fail(string where, Exception ex, string message)
    {
        System.Diagnostics.Trace.TraceError("FeedReview." + where + " failed: " + ex);
        return new { ok = false, error = message };
    }
}

/// <summary>
/// Reads feed products out of a sale voucher's narration. Two layouts are known:
///   DM:      BY DMNO/1344/BJFS DATE 23/11/2026 BEING SALE OF BRONIX BROILER FINISHER CRUMBS QTY NOS 120 KG 6000.00 @ 46.80
///   Invoice: ... INV NO 30 DT.20/Nov/26 LAYER BAL. 10% 12250 KG 245 NO @ 51HSN Code0.00
/// Several products in one narration are each read up to their own "@ rate".
/// </summary>
public static class FeedNarration
{
    public class Item { public string Product; public decimal Kg, Nos, Rate; }

    private const RegexOptions O = RegexOptions.IgnoreCase | RegexOptions.CultureInvariant;
    private static readonly Regex Spaces = new Regex(@"\s+", O);
    // "... QTY [NOS] 120 KG 6000.00 @ 46.80"
    private static readonly Regex QtyFirst = new Regex(
        @"^(?<p>.*?)\s+QTY\b[\s:.]*(?:(?:NOS|NO|BAGS?)\b[\s:.]*)?(?<n>\d+(?:\.\d+)?)?\s*(?:(?:NOS|NO|BAGS?)\b\s*)?KGS?\b[\s:.]*(?<k>\d+(?:\.\d+)?)", O);
    // "... 12250 KG 245 NO"
    private static readonly Regex KgFirst = new Regex(
        @"^(?<p>.*?)\s*(?<k>\d+(?:\.\d+)?)\s*KGS?\b[\s:.]*(?:(?<n>\d+(?:\.\d+)?)\s*(?:NOS|NO|BAGS?)\b)?", O);
    private static readonly Regex Rate = new Regex(@"^\s*(?:RS\.?\s*)?(?<r>\d+(?:\.\d+)?)", O);
    private static readonly Regex Header = new Regex(@"^.*?\bBEING\s+SALES?\s+OF\b", O);
    private static readonly Regex InvDate = new Regex(@"^.*\bDT\.?\s*\d{1,2}[/-][A-Z0-9]{2,3}[/-]\d{2,4}", O);
    private static readonly Regex Lead = new Regex(
        @"^(?:\s|[,;&+/-]|\bAND\b|\bHSN\s*CODE\s*[\d.]*|\bBEING\s+SALES?\s+OF\b|\bSALES?\s+OF\b)+", O);

    public static List<Item> Parse(string narration)
    {
        var items = new List<Item>();
        if (string.IsNullOrWhiteSpace(narration)) return items;
        string n = Spaces.Replace(narration, " ").Trim();

        // drop the header: up to "BEING SALE OF", else up to the last "DT.20/Nov/26"
        var h = Header.Match(n);
        if (h.Success) n = n.Substring(h.Length);
        else
        {
            var dt = InvDate.Match(n);
            if (dt.Success) n = n.Substring(dt.Length);
        }

        string[] parts = n.Split('@');
        for (int i = 0; i + 1 < parts.Length; i++)
        {
            string desc = parts[i];
            if (i > 0)
            {
                var rp = Rate.Match(desc);      // this piece starts with the previous item's rate
                if (rp.Success) desc = desc.Substring(rp.Length);
            }
            desc = Lead.Replace(desc, "").Trim();
            var rm = Rate.Match(parts[i + 1]);
            if (!rm.Success || desc.Length == 0) continue;

            Match m = QtyFirst.Match(desc);
            if (!m.Success) m = KgFirst.Match(desc);
            if (!m.Success) continue;
            string prod = Lead.Replace(m.Groups["p"].Value, "").Trim().TrimEnd(',', '-', ':', ' ');
            if (prod.Length == 0) continue;

            items.Add(new Item
            {
                Product = prod.ToUpperInvariant(),
                Kg = Num(m.Groups["k"].Value),
                Nos = Num(m.Groups["n"].Value),
                Rate = Num(rm.Groups["r"].Value)
            });
        }
        return items;
    }

    /// <summary>Feed group from the product name (same rules as dbo.fn_Feed_Group).</summary>
    public static string Group(string product)
    {
        string p = (product ?? "").ToUpperInvariant();
        if (p.Contains("SONALI")) return "Sonali";
        if (p.Contains("LAYER") || p.Contains("LAYNIX")) return "Layer";
        if (p.Contains("BROIL") || p.Contains("BRONIX")) return "Broiler";
        return "Other";
    }

    private static decimal Num(string s)
    {
        decimal d;
        return decimal.TryParse(s, NumberStyles.Number, CultureInfo.InvariantCulture, out d) ? d : 0;
    }
}
