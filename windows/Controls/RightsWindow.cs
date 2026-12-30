using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using static MarGibFiles.Services.LocalizationService;
using CheckBox = System.Windows.Controls.CheckBox;
using HorizontalAlignment = System.Windows.HorizontalAlignment;

namespace MarGibFiles.Controls;

/// <summary>Who may read, change and run a file on a server.</summary>
internal static class RightsWindow
{
    public const int UsualFile = 0b110_100_100, UsualFolder = 0b111_101_101;

    /// <param name="rights">As they are now; -1 when the server does not tell them.</param>
    /// <returns>Null when cancelled.</returns>
    public static (int Rights, bool WithInside)? Ask(Window owner, string name, bool isFolder, int rights)
    {
        (int, bool)? result = null;
        int now = rights < 0 ? isFolder ? UsualFolder : UsualFile : rights & 0x1FF;
        bool isFilling = false;
        var win = Ui.Dialog(owner, T("Permissions: {0}", name), 460);
        var table = new Grid { Margin = new Thickness(0, 4, 0, 0) };
        table.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.4, GridUnitType.Star) });
        for (int i = 0; i < 3; i++) table.ColumnDefinitions.Add(new ColumnDefinition());
        for (int i = 0; i < 4; i++) table.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        var boxes = new CheckBox[9];
        var number = Ui.Input("", 70);
        number.MaxLength = 3;
        var warning = Ui.Text(T("Everybody on this server could change it. Hosting companies often refuse to show such files."), "AccentAmber", 12);
        warning.Margin = new Thickness(0, 12, 0, 0);
        void Put(UIElement part, int row, int column)
        {
            Grid.SetRow(part, row);
            Grid.SetColumn(part, column);
            table.Children.Add(part);
        }
        void Show(bool withNumber = true)
        {
            isFilling = true;
            for (int i = 0; i < 9; i++) boxes[i].IsChecked = (now >> (8 - i) & 1) != 0;
            if (withNumber) number.Text = Convert.ToString(now, 8).PadLeft(3, '0');
            isFilling = false;
            warning.Visibility = (now & 2) != 0 ? Visibility.Visible : Visibility.Collapsed;
        }
        string[] who = { T("Owner"), T("Group"), T("Everybody else") }, what = { T("Read"), T("Write"), T(isFolder ? "Enter|folder" : "Run|file") };
        for (int c = 0; c < 3; c++)
        {
            var title = Ui.Note(what[c]);
            title.HorizontalAlignment = HorizontalAlignment.Center;
            Put(title, 0, c + 1);
        }
        for (int r = 0; r < 3; r++)
        {
            var title = Ui.Text(who[r], size: 13);
            (title.VerticalAlignment, title.Margin) = (VerticalAlignment.Center, new Thickness(0, 6, 0, 6));
            Put(title, r + 1, 0);
            for (int c = 0; c < 3; c++)
            {
                int bit = 8 - (r * 3 + c);
                var box = boxes[r * 3 + c] = new CheckBox { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
                AutomationProperties.SetName(box, $"{who[r]}: {what[c]}");
                void Change()
                {
                    if (isFilling) return;
                    now = box.IsChecked == true ? now | 1 << bit : now & ~(1 << bit);
                    Show();
                }
                box.Checked += (_, _) => Change();
                box.Unchecked += (_, _) => Change();
                Put(box, r + 1, c + 1);
            }
        }
        var accept = Ui.Button(win, T("Change"), () => { }, main: true);
        number.TextChanged += (_, _) =>
        {
            bool isNumber = number.Text.Length == 3 && number.Text.All(x => x is >= '0' and <= '7');
            accept.IsEnabled = isNumber;
            if (isFilling || !isNumber) return;
            now = Convert.ToInt32(number.Text, 8);
            Show(withNumber: false);
        };
        AutomationProperties.SetName(number, T("The same as a number"));
        var line = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal, Margin = new Thickness(0, 12, 0, 0) };
        var words = Ui.Text(T("The same as a number"));
        (words.VerticalAlignment, words.Margin) = (VerticalAlignment.Center, new Thickness(0, 0, 10, 0));
        line.Children.Add(words);
        line.Children.Add(number);
        var inside = Ui.Check(T("Also for everything inside"), false);
        inside.Margin = new Thickness(0, 12, 0, 0);
        var about = Ui.Note(T("Files inside do not get the right to be entered."));
        about.Margin = new Thickness(24, 3, 0, 0);
        inside.Visibility = about.Visibility = isFolder ? Visibility.Visible : Visibility.Collapsed;
        accept.Click += (_, _) => { result = (now, isFolder && inside.IsChecked == true); win.Close(); };
        win.Content = Ui.Rows(null, table, line, inside, about, warning, Ui.Bottom(null, Ui.Cancel(win), accept));
        Show();
        win.Loaded += (_, _) => boxes[0].Focus();
        win.ShowDialog();
        return result;
    }
}
