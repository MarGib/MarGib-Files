using System;
using System.Collections.Generic;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media.Imaging;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Image = System.Windows.Controls.Image;
using TextBox = System.Windows.Controls.TextBox;

namespace MarGibFiles.Controls;

/// <summary>What a file tells about itself, for the column beside the preview and for the window with metadata.</summary>
internal static class FactsView
{
    /// <summary>Values that can be marked and copied.</summary>
    public static Grid Table(IEnumerable<(string Name, string Value)> rows, double left, double size)
    {
        var table = new Grid();
        table.ColumnDefinitions.Add(left > 0 ? new ColumnDefinition { Width = new GridLength(left) } : new ColumnDefinition { Width = GridLength.Auto });
        table.ColumnDefinitions.Add(new ColumnDefinition());
        foreach (var (name, value) in rows)
        {
            int row = table.RowDefinitions.Count;
            table.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            var title = Ui.Note(name);
            (title.FontSize, title.Margin) = (size, left > 0 ? new Thickness(0, 4, 8, 4) : new Thickness(0, 5, 22, 5));
            var text = Value(name, value, size);
            Grid.SetRow(title, row);
            Grid.SetRow(text, row);
            Grid.SetColumn(text, 1);
            table.Children.Add(title);
            table.Children.Add(text);
        }
        return table;
    }

    private static TextBox Value(string name, string value, double size)
    {
        var text = new TextBox
        {
            Text = value, IsReadOnly = true, IsUndoEnabled = false, BorderThickness = new Thickness(0), Background = System.Windows.Media.Brushes.Transparent, Padding = new Thickness(0, 3, 0, 3),
            TextWrapping = TextWrapping.Wrap, FontSize = size, IsTabStop = false, VerticalAlignment = VerticalAlignment.Top, MinHeight = 0
        };
        AutomationProperties.SetName(text, name);
        return text;
    }

    /// <summary>The place itself appears only when somebody asks for it.</summary>
    public static StackPanel Place(Window window, (double North, double East) place, double size)
    {
        var title = Ui.Note(T("Location"));
        var value = Value(T("Location"), T("saved in the file"), size);
        System.Windows.Controls.Button button = null!;
        bool isShown = false;
        button = Ui.Button(window, T("Show"), () =>
        {
            string text = FileFacts.PlaceText(place);
            if (!isShown) (isShown, value.Text, button.Content) = (true, text, T("Copy"));
            else
                try { System.Windows.Clipboard.SetText(text); button.Content = T("Copied"); }
                catch (System.Runtime.InteropServices.ExternalException) { } // held by another program
        });
        (title.FontSize, button.Margin, button.Padding, button.HorizontalAlignment) = (size, new Thickness(0, 4, 0, 0), new Thickness(12, 3, 12, 4), System.Windows.HorizontalAlignment.Left);
        return new StackPanel { Margin = new Thickness(0, 8, 0, 4), Children = { title, value, button } };
    }

    public static StackPanel Column(Window window, FileFacts facts, BitmapSource? cover)
    {
        const double left = 92, size = 11.5;
        var all = new StackPanel { Margin = new Thickness(12, 8, 10, 12) };
        if (cover != null) all.Children.Add(new Image { Source = cover, MaxWidth = 150, MaxHeight = 150, HorizontalAlignment = System.Windows.HorizontalAlignment.Left, Margin = new Thickness(0, 0, 0, 10) });
        all.Children.Add(Table(facts.Rows, left, size));
        if (facts.Place is { } place) all.Children.Add(Place(window, place, size));
        var title = Ui.Text(T("File"), bold: true);
        title.Margin = new Thickness(0, facts.Rows.Count > 0 ? 12 : 0, 0, 4);
        all.Children.Add(title);
        all.Children.Add(Table(facts.File, left, size));
        return all;
    }
}
