using System;
using System.Collections.Generic;
using System.Linq;

namespace MarGibFiles.Models;

/// <summary>The order of the buttons in the toolbar.</summary>
public static class ButtonOrder
{
    /// <summary>The buttons as the user has put them. One that is new in this version comes after the one it follows at first.</summary>
    public static List<string> Of(IReadOnlyList<string> first, IEnumerable<string> chosen)
    {
        var order = chosen.Where(first.Contains).Distinct().ToList();
        for (int n = 0; n < first.Count; n++)
            if (!order.Contains(first[n])) order.Insert(n == 0 ? 0 : order.IndexOf(first[n - 1]) + 1, first[n]);
        return order;
    }
}
