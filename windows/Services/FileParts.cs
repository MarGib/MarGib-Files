using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;

namespace MarGibFiles.Services;

/// <summary>Numbers of the parts of a file that was cut: name.001, name.002 and so on.</summary>
public static class FileParts
{
    /// <summary>How many parts there should be, by the highest number, and the names of those that are not there.</summary>
    public static (int Count, List<string> Missing) Find(string name, IEnumerable<string> namesInFolder)
    {
        var numbers = new HashSet<int>();
        foreach (string other in namesInFolder)
        {
            if (other.Length != name.Length + 4 || other[name.Length] != '.' || !other.StartsWith(name, StringComparison.OrdinalIgnoreCase)) continue;
            string end = other.Substring(name.Length + 1);
            if (end.All(c => c is >= '0' and <= '9') && int.Parse(end, CultureInfo.InvariantCulture) is > 0 and var number) numbers.Add(number);
        }
        int count = numbers.Count == 0 ? 0 : numbers.Max();
        return (count, Enumerable.Range(1, count).Where(n => !numbers.Contains(n)).Select(n => $"{name}.{n:000}").ToList());
    }
}
