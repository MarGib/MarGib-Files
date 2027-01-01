using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Threading.Tasks;
using System.Windows.Media.Imaging;

namespace MarGibFiles.Services;

/// <summary>What the list beside the preview shows about a file.</summary>
internal sealed class Thumbnail
{
    public BitmapSource? Picture;
    public string Duration = "";
}

/// <summary>Small pictures of the rows that are on the screen, as Windows makes them for Explorer. The last asked for comes first.</summary>
internal sealed class Thumbnails
{
    private const int Kept = 200, Waiting = 60, Slow = 2000;
    private readonly int _size, _most;
    private readonly bool _isNear;
    private readonly Action<AlbumEntry> _ready;
    private readonly Dictionary<int, LinkedListNode<(int Id, Thumbnail Thumbnail)>> _known = new();
    private readonly LinkedList<(int Id, Thumbnail Thumbnail)> _order = new();
    private readonly List<AlbumEntry> _wanted = new();
    private int _running;
    private bool _isOff;

    /// <param name="size">In pixels, of the longer side.</param>
    /// <param name="isNear">On a disk of this computer. In the network there is one at a time, and none when it takes too long.</param>
    public Thumbnails(int size, bool isNear, Action<AlbumEntry> ready) => (_size, _isNear, _most, _ready) = (size, isNear, isNear ? 2 : 1, ready);

    /// <summary>Null when it is not there yet; it comes later then.</summary>
    public Thumbnail? Of(AlbumEntry entry)
    {
        if (_known.TryGetValue(entry.Id, out var node))
        {
            _order.Remove(node);
            _order.AddFirst(node);
            return node.Value.Thumbnail;
        }
        if (_isOff || entry.IsAway || entry.IsGone) return null;
        _wanted.Remove(entry);
        _wanted.Add(entry);
        if (_wanted.Count > Waiting) _wanted.RemoveAt(0);
        Start();
        return null;
    }

    public void Forget(AlbumEntry entry)
    {
        if (!_known.TryGetValue(entry.Id, out var node)) return;
        _order.Remove(node);
        _known.Remove(entry.Id);
    }

    public void Stop() => _isOff = true;

    private async void Start()
    {
        if (_running >= _most) return;
        _running++;
        while (!_isOff && _wanted.Count > 0)
        {
            var entry = _wanted[_wanted.Count - 1];
            _wanted.RemoveAt(_wanted.Count - 1);
            string path = entry.Path;
            bool isCloud = entry.Item.IsCloudOnly;
            var watch = Stopwatch.StartNew();
            var made = await Task.Run(() =>
            {
                string duration = "";
                var picture = entry.Item.FileKind is "book" or "pdf" ? isCloud ? null : Books.PageSource.Cover(path, _size) : ShellFile.Frame(path, _size, out _, out duration, isCloud);
                return new Thumbnail { Picture = picture, Duration = duration };
            });
            if (!_isNear && watch.ElapsedMilliseconds > Slow) _isOff = true;
            _wanted.Remove(entry);
            if (_known.ContainsKey(entry.Id)) continue;
            _known[entry.Id] = _order.AddFirst((entry.Id, made));
            if (_order.Count > Kept)
            {
                _known.Remove(_order.Last.Value.Id);
                _order.RemoveLast();
            }
            _ready(entry);
        }
        _running--;
    }
}
