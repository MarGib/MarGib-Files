using System;
using System.IO;
using System.Linq;
using System.Text;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using MarGibFiles.Controls;
using static MarGibFiles.Services.LocalizationService;
using HorizontalAlignment = System.Windows.HorizontalAlignment;
using Orientation = System.Windows.Controls.Orientation;
using TextBox = System.Windows.Controls.TextBox;

namespace MarGibFiles.Services;

/// <summary>The text editor. It keeps the encoding of the file and never loses changes, neither its own nor those of another program.</summary>
public static class EditorService
{
    private const int LargestFile = 2 * 1024 * 1024;

    /// <summary>True when the file was saved.</summary>
    public static bool OpenEditor(Window owner, string path)
    {
        string name = Path.GetFileName(path), text;
        Encoding encoding;
        DateTime onDisk;
        try
        {
            if (new FileInfo(path).Length > LargestFile)
            {
                DialogsService.ShowInfo(owner, name, T("Files over 2 MB open in the viewer."));
                QuickLookService.Show(owner, path);
                return false;
            }
            onDisk = File.GetLastWriteTimeUtc(path);
            byte[] bytes = File.ReadAllBytes(path);
            (text, encoding) = TextFiles.Decode(bytes, bytes.Length);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            DialogsService.ShowInfo(owner, name, ex.Message, "✕", "#EF4444");
            return false;
        }

        bool saved = false;
        var win = Ui.Dialog(owner, name, 940, 660);

        var body = new TextBox
        {
            Text = text, AcceptsReturn = true, AcceptsTab = true, BorderThickness = new Thickness(0), Padding = new Thickness(12, 10, 12, 10),
            FontFamily = new System.Windows.Media.FontFamily("Cascadia Mono, Consolas"), FontSize = 13, VerticalContentAlignment = VerticalAlignment.Top,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Auto, IsUndoEnabled = true
        };
        System.Windows.Automation.AutomationProperties.SetName(body, name);
        body.SetResourceReference(System.Windows.Controls.Control.BackgroundProperty, "BgPrimary");

        var status = Ui.Note("");
        status.TextWrapping = TextWrapping.NoWrap;
        status.TextTrimming = TextTrimming.CharacterEllipsis;
        string original = text;
        bool unix = text.IndexOf('\n') >= 0 && !text.Contains("\r\n"); // Enter writes the line ends of Windows, which such a file does not use
        bool IsChanged() => body.Text != original;

        void ShowStatus()
        {
            if (!body.IsLoaded) return; // line numbers are known only after the layout
            int line = body.GetLineIndexFromCharacterIndex(body.CaretIndex);
            int column = body.CaretIndex - Math.Max(0, body.GetCharacterIndexFromLineIndex(Math.Max(0, line)));
            status.Text = T("Line {0}, column {1}", line + 1, column + 1) + "   •   " + T("Lines: {0}", body.LineCount) + "   •   " + TextFiles.NameOf(encoding);
        }

        bool Save()
        {
            try
            {
                if (File.Exists(path) && File.GetLastWriteTimeUtc(path) != onDisk
                    && !DialogsService.ShowConfirm(win, T("The file was changed by another program."), T("Saving replaces those changes."), isDanger: true, yes: T("Save anyway"))) return false;
                encoding = TextFiles.Save(path, unix ? body.Text.Replace("\r\n", "\n") : body.Text, encoding);
                onDisk = File.GetLastWriteTimeUtc(path);
                original = body.Text;
                win.Title = name;
                ShowStatus();
                return saved = true;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                DialogsService.ShowInfo(win, name, ex.Message, "✕", "#EF4444");
                return false;
            }
        }

        // ── Finding ──

        var find = Ui.Input(width: 220);
        System.Windows.Automation.AutomationProperties.SetName(find, T("Find"));
        var nothing = Ui.Note("");
        nothing.VerticalAlignment = VerticalAlignment.Center;
        nothing.Margin = new Thickness(10, 0, 0, 0);
        void FindNext(bool back)
        {
            string all = body.Text, what = find.Text;
            nothing.Text = "";
            if (what.Length == 0 || all.Length == 0) return;
            const StringComparison how = StringComparison.CurrentCultureIgnoreCase;
            int from = back ? body.SelectionStart - 1 : body.SelectionStart + body.SelectionLength;
            int at = back ? (from >= 0 ? all.LastIndexOf(what, from, how) : -1) : all.IndexOf(what, Math.Min(from, all.Length), how);
            if (at < 0) at = back ? all.LastIndexOf(what, how) : all.IndexOf(what, how);
            if (at < 0) { nothing.Text = T("Nothing found"); return; }
            bool typing = find.IsKeyboardFocused;
            body.Focus(); // a selection is drawn only in a field that has had the focus
            body.Select(at, what.Length);
            body.ScrollToLine(Math.Max(0, body.GetLineIndexFromCharacterIndex(at)));
            if (typing) find.Focus();
        }
        var findRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(12, 8, 12, 8), Visibility = Visibility.Collapsed };
        findRow.Children.Add(find);
        findRow.Children.Add(Ui.Button(win, "↑", () => FindNext(true)));
        findRow.Children.Add(Ui.Button(win, "↓", () => FindNext(false)));
        foreach (var b in findRow.Children.OfType<System.Windows.Controls.Button>()) b.MinWidth = 36;
        findRow.Children.Add(nothing);

        void ShowFind()
        {
            findRow.Visibility = Visibility.Visible;
            if (body.SelectionLength > 0 && body.SelectedText.IndexOf('\n') < 0) find.Text = body.SelectedText;
            win.Dispatcher.BeginInvoke(new Action(() => { find.Focus(); find.SelectAll(); }), System.Windows.Threading.DispatcherPriority.Input);
        }

        // ── The window ──

        var wrap = new System.Windows.Controls.CheckBox { Content = T("Wrap lines"), VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 6, 0) };
        wrap.Click += (_, _) => body.TextWrapping = wrap.IsChecked == true ? TextWrapping.Wrap : TextWrapping.NoWrap;
        var bottom = new DockPanel { Margin = new Thickness(12, 8, 12, 9) };
        var right = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        var saveButton = Ui.Button(win, T("Save"), () => Save(), main: true);
        saveButton.IsDefault = false; // Enter belongs to the text
        saveButton.ToolTip = "Ctrl+S";
        right.Children.Add(wrap);
        right.Children.Add(Ui.Button(win, T("Find"), ShowFind));
        right.Children.Add(saveButton);
        DockPanel.SetDock(right, Dock.Right);
        bottom.Children.Add(right);
        status.VerticalAlignment = VerticalAlignment.Center;
        bottom.Children.Add(status);

        var root = new DockPanel();
        DockPanel.SetDock(findRow, Dock.Top);
        DockPanel.SetDock(bottom, Dock.Bottom);
        root.Children.Add(findRow);
        root.Children.Add(bottom);
        root.Children.Add(body);
        win.Content = root;

        body.TextChanged += (_, _) => { win.Title = IsChanged() ? "● " + name : name; ShowStatus(); };
        body.SelectionChanged += (_, _) => ShowStatus();
        find.PreviewKeyDown += (_, e) => { if (e.Key == Key.Enter) { e.Handled = true; FindNext(Keyboard.Modifiers == ModifierKeys.Shift); } };
        win.PreviewKeyDown += (_, e) =>
        {
            if (Keyboard.Modifiers == ModifierKeys.Control && e.Key == Key.S) { e.Handled = true; Save(); }
            else if (Keyboard.Modifiers == ModifierKeys.Control && e.Key == Key.F) { e.Handled = true; ShowFind(); }
            else if (e.Key == Key.F3) { e.Handled = true; FindNext(Keyboard.Modifiers == ModifierKeys.Shift); }
        };
        win.Closing += (_, e) =>
        {
            if (!IsChanged()) return;
            switch (DialogsService.AskToSave(win, T("Save changes to “{0}”?", name)))
            {
                case true: e.Cancel = !Save(); break;
                case null: e.Cancel = true; break;
            }
        };
        win.Loaded += (_, _) => { body.Focus(); body.CaretIndex = 0; ShowStatus(); };
        win.ShowDialog();
        return saved;
    }
}
