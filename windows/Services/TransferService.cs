using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using MarGibFiles.Models;

namespace MarGibFiles.Services;

/// <summary>Copying and moving in the background, with progress, pause and undo. One bad file does not stop the rest.</summary>
public static class TransferService
{
    public static ObservableCollection<TransferJob> Jobs { get; } = new();
    public static double SpeedLimitMbps { get; set; } = 0; // 0 = unlimited

    private static readonly ConcurrentDictionary<string, SemaphoreSlim> DriveLocks = new(StringComparer.OrdinalIgnoreCase);

    private const uint ES_CONTINUOUS = 0x80000000;
    private const uint ES_SYSTEM_REQUIRED = 0x00000001;

    [DllImport("kernel32.dll")]
    private static extern uint SetThreadExecutionState(uint flags);

    /// <summary>One file or folder to transfer and the exact path it should get.</summary>
    public sealed class Source
    {
        public Source(string path, string target, bool isDirectory) { Path = path; Target = target; IsDirectory = isDirectory; }
        public string Path { get; }
        public string Target { get; }
        public bool IsDirectory { get; }
    }

    private sealed class Step
    {
        public string From = "", To = "";
        public long Size;
        public bool IsFolder;
        public Source Root = null!;
    }

    public static Task RunLocalCopyOrMoveAsync(
        List<FileEntryItem> items,
        string destFolder,
        bool isMove,
        Action<TransferJob> onJobAdded,
        Action onCompleted,
        Func<string, string, (DialogsService.ConflictResolution Action, bool ApplyAll)>? onConflict = null)
    {
        var sources = items.Where(i => !i.IsParentEntry && !i.IsRemote)
            .Select(i => new Source(i.FullPath, Path.Combine(destFolder, Path.GetFileName(i.FullPath.TrimEnd('\\'))), i.IsDirectory)).ToList();
        return RunAsync(sources, destFolder, isMove, onJobAdded, onCompleted, onConflict);
    }

    /// <param name="onConflict">Asked for every existing target; without it existing files are replaced through the Recycle Bin.</param>
    public static Task RunAsync(
        List<Source> sources,
        string destFolder,
        bool isMove,
        Action<TransferJob> onJobAdded,
        Action onCompleted,
        Func<string, string, (DialogsService.ConflictResolution Action, bool ApplyAll)>? onConflict = null)
    {
        if (sources.Count == 0) return Task.CompletedTask;
        string verb = isMove
            ? UiStrings.Pick("Move", "Przenoszenie", "Verschieben", "Déplacement", "Spostamento", "Mover", "Verplaatsen", "Mover", "Přesun", "Переміщення")
            : UiStrings.Pick("Copy", "Kopiowanie", "Kopieren", "Copie", "Copia", "Copiar", "Kopiëren", "Copiar", "Kopírování", "Копіювання");
        string what = sources.Count == 1 ? Path.GetFileName(sources[0].Path) : sources.Count.ToString();
        string where = Path.GetFileName(destFolder.TrimEnd('\\')) is { Length: > 0 } n ? n : destFolder;
        var job = new TransferJob { Operation = isMove ? "Move" : "Copy", Title = $"{verb}: {what} → {where}" };
        onJobAdded(job);

        // Its own thread: the request to stay awake belongs to a thread, and a long copy should not hold one of the pool
        return Task.Factory.StartNew(() =>
        {
            SetThreadExecutionState(ES_CONTINUOUS | ES_SYSTEM_REQUIRED);
            try { new Runner(job, sources, destFolder, isMove, onConflict).Run(); }
            catch (OperationCanceledException)
            {
                job.DetailText = UiStrings.Pick("Cancelled", "Przerwano", "Abgebrochen", "Annulé", "Annullato", "Cancelado", "Geannuleerd", "Cancelado", "Zrušeno", "Скасовано");
                job.IsFailed = true;
            }
            catch (Exception ex)
            {
                job.Errors.Add(ex.Message);
                job.DetailText = ex.Message;
                job.IsFailed = true;
            }
            finally
            {
                SetThreadExecutionState(ES_CONTINUOUS);
                onCompleted();
            }
        }, CancellationToken.None, TaskCreationOptions.LongRunning, TaskScheduler.Default);
    }

    private sealed class Runner
    {
        private readonly TransferJob _job;
        private readonly List<Source> _sources;
        private readonly string _dest;
        private readonly bool _isMove;
        private readonly Func<string, string, (DialogsService.ConflictResolution Action, bool ApplyAll)>? _onConflict;
        private readonly UndoAction _undo;
        private readonly Stopwatch _clock = new();
        private DialogsService.ConflictResolution? _remembered;
        private long _total, _done, _lastReport;
        private int _files, _filesDone;

        public Runner(TransferJob job, List<Source> sources, string dest, bool isMove, Func<string, string, (DialogsService.ConflictResolution, bool)>? onConflict)
        {
            _job = job; _sources = sources; _dest = dest; _isMove = isMove; _onConflict = onConflict;
            _undo = new UndoAction { Title = job.Title };
        }

        public void Run()
        {
            using var turn = WaitForDrive();
            var steps = new List<Step>();
            foreach (var s in _sources) Plan(s, steps);
            _files = steps.Count(s => !s.IsFolder);
            _total = Math.Max(1, steps.Sum(s => s.Size));
            CheckSpace(steps);

            _clock.Start();
            var failedRoots = new HashSet<Source>();
            foreach (var step in steps)
            {
                _job.Cts.Token.ThrowIfCancellationRequested();
                _job.PauseEvent.Wait(_job.Cts.Token);
                try
                {
                    if (!Do(step)) failedRoots.Add(step.Root);
                }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or Win32Exception or NotSupportedException or ArgumentException)
                {
                    failedRoots.Add(step.Root);
                    _job.Errors.Add($"{step.From}\n{ex.Message}");
                }
            }

            if (_isMove)
                foreach (var s in _sources.Where(s => s.IsDirectory)) RemoveEmptyFolders(s.Path);
            if (_undo.Steps.Count > 0) HistoryService.Record(_undo);

            _job.Percent = 100;
            string count = $"{_filesDone}/{_files} • {FileEntryItem.FormatBytes(_done)}";
            _job.SpeedText = "";
            _job.DetailText = _job.Errors.Count == 0
                ? $"{UiStrings.Pick("Done", "Gotowe", "Fertig", "Terminé", "Fatto", "Listo", "Klaar", "Concluído", "Hotovo", "Готово")} • {count}"
                : $"{UiStrings.Pick("Errors", "Błędy", "Fehler", "Erreurs", "Errori", "Errores", "Fouten", "Erros", "Chyby", "Помилки")}: {_job.Errors.Count} • {count}";
            _job.IsDone = true;
        }

        /// <summary>Lists what has to be done before anything is touched.</summary>
        private void Plan(Source s, List<Step> steps)
        {
            if (!s.IsDirectory)
            {
                steps.Add(new Step { From = s.Path, To = s.Target, Size = SizeOf(s.Path), Root = s });
                return;
            }

            string inside = Path.GetFullPath(s.Path).TrimEnd('\\') + "\\";
            if ((Path.GetFullPath(s.Target).TrimEnd('\\') + "\\").StartsWith(inside, StringComparison.OrdinalIgnoreCase) && !Same(s.Path, s.Target))
                throw new IOException(UiStrings.Pick("A folder cannot be put inside itself.", "Folderu nie można umieścić w nim samym.", "Ein Ordner kann nicht in sich selbst liegen.", "Un dossier ne peut pas être placé dans lui-même.", "Una cartella non può essere inserita in sé stessa.", "Una carpeta no puede ponerse dentro de sí misma.", "Een map kan niet in zichzelf worden geplaatst.", "Uma pasta não pode ser colocada dentro de si própria.", "Složku nelze vložit do ní samotné.", "Папку не можна помістити в саму себе."));

            string target = s.Target;
            if (Same(s.Path, target))
            {
                if (_isMove) return;
                target = FreeName(target);
            }
            // On the same disk a folder that is not there yet only gets a new path
            if (_isMove && SameDisk(s.Path, target) && !Directory.Exists(target) && !File.Exists(target))
            {
                steps.Add(new Step { From = s.Path, To = target, IsFolder = true, Root = s });
                return;
            }

            var stack = new Stack<(string From, string To)>();
            stack.Push((s.Path, target));
            while (stack.Count > 0)
            {
                _job.Cts.Token.ThrowIfCancellationRequested();
                var (from, to) = stack.Pop();
                steps.Add(new Step { From = from, To = to, IsFolder = true, Root = s });
                List<DirectoryEntry> entries;
                try { entries = DirectoryReader.Read(from); }
                catch (Win32Exception ex) { _job.Errors.Add($"{from}\n{ex.Message}"); continue; }
                foreach (var e in entries)
                {
                    string child = Path.Combine(from, e.Name), childTarget = Path.Combine(to, e.Name);
                    if (e.IsLink && e.IsDirectory)
                    {
                        // What a link points to stays where it is; following it could copy the same files without end
                        _job.Errors.Add($"{child}\n{UiStrings.Pick("Link to a folder, skipped.", "Dowiązanie do folderu, pominięto.", "Verknüpfung zu einem Ordner, übersprungen.", "Lien vers un dossier, ignoré.", "Collegamento a una cartella, ignorato.", "Enlace a una carpeta, omitido.", "Koppeling naar een map, overgeslagen.", "Ligação para uma pasta, ignorada.", "Odkaz na složku, přeskočeno.", "Посилання на папку, пропущено.")}");
                    }
                    else if (e.IsDirectory) stack.Push((child, childTarget));
                    else steps.Add(new Step { From = child, To = childTarget, Size = e.Size, Root = s });
                }
            }
        }

        private void CheckSpace(List<Step> steps)
        {
            long needed = steps.Where(s => !(_isMove && SameDisk(s.From, s.To))).Sum(s => s.Size);
            if (needed == 0) return;
            try
            {
                string root = Path.GetPathRoot(_dest) ?? "";
                if (root.StartsWith(@"\\", StringComparison.Ordinal)) return; // a server does not tell
                long free = new DriveInfo(root).AvailableFreeSpace;
                if (needed <= free) return;
                string need = FileEntryItem.FormatBytes(needed), have = FileEntryItem.FormatBytes(free);
                throw new InvalidOperationException(UiStrings.Pick(
                    $"Not enough space on {root}: {need} needed, {have} free. Nothing was copied.", $"Za mało miejsca na {root}: potrzeba {need}, wolne {have}. Niczego nie skopiowano.",
                    $"Zu wenig Platz auf {root}: {need} nötig, {have} frei. Es wurde nichts kopiert.", $"Espace insuffisant sur {root} : {need} nécessaires, {have} libres. Rien n’a été copié.",
                    $"Spazio insufficiente su {root}: servono {need}, liberi {have}. Non è stato copiato nulla.", $"No hay espacio suficiente en {root}: se necesitan {need} y hay {have} libres. No se ha copiado nada.",
                    $"Te weinig ruimte op {root}: {need} nodig, {have} vrij. Er is niets gekopieerd.", $"Espaço insuficiente em {root}: são precisos {need}, há {have} livres. Nada foi copiado.",
                    $"Na {root} není dost místa: potřeba {need}, volných {have}. Nic se nezkopírovalo.", $"Недостатньо місця на {root}: потрібно {need}, вільно {have}. Нічого не скопійовано."));
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException) { }
        }

        /// <returns>False when the user chose to leave this file out.</returns>
        private bool Do(Step step)
        {
            string from = step.From, to = step.To;
            if (step.IsFolder)
            {
                if (_isMove && SameDisk(from, to) && !Directory.Exists(to))
                {
                    if (DirectoryIsWholeStep(step))
                    {
                        SafeCopy.Rename(from, to);
                        _undo.Steps.Add(new UndoStep { Kind = UndoStepKind.Moved, From = from, To = to, IsDirectory = true });
                        return true;
                    }
                }
                if (!Directory.Exists(SafeCopy.Long(to)))
                {
                    Directory.CreateDirectory(SafeCopy.Long(to));
                    _undo.Steps.Add(new UndoStep { Kind = UndoStepKind.CreatedFolder, To = to, IsDirectory = true });
                }
                return true;
            }

            bool replace = false;
            if (Same(from, to))
            {
                if (_isMove) { Finish(step.Size, from); return true; }
                to = FreeName(to);
            }
            else if (File.Exists(SafeCopy.Long(to)))
            {
                switch (AskAboutConflict(from, to))
                {
                    case DialogsService.ConflictResolution.Cancel:
                        _job.Cts.Cancel();
                        throw new OperationCanceledException();
                    case DialogsService.ConflictResolution.Skip:
                    case DialogsService.ConflictResolution.ReplaceOlder when File.GetLastWriteTimeUtc(from) <= File.GetLastWriteTimeUtc(to):
                        Finish(step.Size, from);
                        return false;
                    case DialogsService.ConflictResolution.KeepBoth: to = FreeName(to); break;
                    default: replace = true; break;
                }
            }

            string name = Path.GetFileName(from);
            long before = _done;
            if (_isMove && SameDisk(from, to))
            {
                if (replace) SafeCopy.MoveToRecycleBin(to);
                if (File.Exists(SafeCopy.Long(to))) SafeCopy.Move(from, to, replace: true, null, _job.Cts.Token);
                else SafeCopy.Rename(from, to);
            }
            else
            {
                void Progress(long bytes)
                {
                    _job.PauseEvent.Wait(_job.Cts.Token);
                    _done = before + bytes;
                    Throttle();
                    Report(name, false);
                }
                try
                {
                    if (_isMove) SafeCopy.Move(from, to, replace, Progress, _job.Cts.Token);
                    else SafeCopy.Copy(from, to, replace, verify: false, Progress, _job.Cts.Token);
                }
                catch { _done = before; throw; }
            }
            _undo.Steps.Add(_isMove
                ? new UndoStep { Kind = UndoStepKind.Moved, From = from, To = to }
                : new UndoStep { Kind = UndoStepKind.Created, To = to });
            _done = before;
            Finish(step.Size, from);
            return true;
        }

        // A folder step stands for the whole tree only when Plan() did not list what is inside
        private bool DirectoryIsWholeStep(Step step) => ReferenceEquals(step.From, step.Root.Path) && !Directory.Exists(step.To);

        private DialogsService.ConflictResolution AskAboutConflict(string from, string to)
        {
            if (_remembered is { } known) return known;
            if (_onConflict == null) return DialogsService.ConflictResolution.Replace;
            _clock.Stop();
            var (choice, all) = _onConflict(from, to);
            _clock.Start();
            if (all && choice != DialogsService.ConflictResolution.Cancel) _remembered = choice;
            return choice;
        }

        private void Finish(long size, string path)
        {
            _done += size;
            _filesDone++;
            Report(Path.GetFileName(path), _filesDone == _files);
        }

        private void Throttle()
        {
            if (SpeedLimitMbps <= 0) return;
            double lag = _done / (1024.0 * 1024.0) / SpeedLimitMbps * 1000.0 - _clock.ElapsedMilliseconds;
            if (lag > 10) Thread.Sleep((int)Math.Min(250, lag));
        }

        private void Report(string name, bool now)
        {
            long ms = _clock.ElapsedMilliseconds;
            if (!now && ms - _lastReport < 100) return;
            _lastReport = ms;
            double speed = _done / Math.Max(0.1, _clock.Elapsed.TotalSeconds);
            string left = "";
            if (speed > 1024 && _total > _done && ms > 1500)
            {
                var t = TimeSpan.FromSeconds((_total - _done) / speed);
                left = t.TotalHours >= 1 ? $" • {(int)t.TotalHours}:{t.Minutes:00}:{t.Seconds:00}" : $" • {t.Minutes}:{t.Seconds:00}";
            }
            _job.Percent = Math.Min(100, _done * 100.0 / _total);
            _job.SpeedText = $"{speed / (1024.0 * 1024.0):0.0} MB/s";
            _job.DetailText = $"{_filesDone}/{_files} • {FileEntryItem.FormatBytes(_done)} / {FileEntryItem.FormatBytes(_total)}{left} • {name}";
        }

        /// <summary>Jobs that write to the same slow disk go one after another, which is faster for all of them.</summary>
        private IDisposable? WaitForDrive()
        {
            string root = Path.GetPathRoot(_dest) ?? "";
            bool slow = root.StartsWith(@"\\", StringComparison.Ordinal);
            try { slow |= !slow && new DriveInfo(root).DriveType is DriveType.Removable or DriveType.Network or DriveType.CDRom; }
            catch (ArgumentException) { }
            if (!slow) return null;
            var gate = DriveLocks.GetOrAdd(root, _ => new SemaphoreSlim(1, 1));
            if (!gate.Wait(0))
            {
                _job.DetailText = UiStrings.Pick("Waiting for", "Czeka na", "Wartet auf", "En attente de", "In attesa di", "Esperando a", "Wacht op", "À espera de", "Čeká na", "Чекає на") + $" {root}";
                gate.Wait(_job.Cts.Token);
            }
            return new Turn(gate);
        }

        private sealed class Turn : IDisposable
        {
            private readonly SemaphoreSlim _gate;
            public Turn(SemaphoreSlim gate) => _gate = gate;
            public void Dispose() => _gate.Release();
        }

        private static void RemoveEmptyFolders(string folder)
        {
            try
            {
                if (!Directory.Exists(SafeCopy.Long(folder))) return;
                foreach (var e in DirectoryReader.TryRead(folder))
                    if (e.IsDirectory && !e.IsLink) RemoveEmptyFolders(Path.Combine(folder, e.Name));
                Directory.Delete(SafeCopy.Long(folder), recursive: false); // refuses when something is still inside
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        }

        private static long SizeOf(string path)
        {
            try { return new FileInfo(SafeCopy.Long(path)).Length; }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return 0; }
        }

        private static bool Same(string a, string b) => string.Equals(a.TrimEnd('\\'), b.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase);

        private static bool SameDisk(string a, string b) =>
            string.Equals(Path.GetPathRoot(a), Path.GetPathRoot(b), StringComparison.OrdinalIgnoreCase);
    }

    /// <summary>"report.pdf" becomes "report (1).pdf", or the next number that is free.</summary>
    public static string FreeName(string path)
    {
        string folder = Path.GetDirectoryName(path) ?? "", stem = Path.GetFileNameWithoutExtension(path), ext = Path.GetExtension(path);
        for (int n = 1; ; n++)
        {
            string candidate = Path.Combine(folder, $"{stem} ({n}){ext}");
            if (!File.Exists(SafeCopy.Long(candidate)) && !Directory.Exists(SafeCopy.Long(candidate))) return candidate;
        }
    }
}
