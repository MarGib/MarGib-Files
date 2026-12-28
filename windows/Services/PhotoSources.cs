using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

/// <summary>A photo or film on a phone, camera or memory card.</summary>
internal sealed class Photo
{
    /// <summary>The place on the device. It stays the same after the cable is plugged in again, unlike the numbers that devices give.</summary>
    public string Path = "";
    public string Id = "";
    public string Name = "";
    public long Size;
    public DateTime Modified;
}

/// <summary>Something that photos come from. Its methods run in the background, and trouble with the source is a <see cref="PhotoSourceException"/>.</summary>
internal interface IPhotoSource : IDisposable
{
    string Name { get; }

    /// <summary>A phone answers with the size after its own conversion only when the file is read, so a different one is no error.</summary>
    bool MayConvert { get; }

    /// <summary>All photos in the order in which they are copied. The number found so far is reported meanwhile.</summary>
    List<Photo> List(Action<int> found, CancellationToken cancel);

    /// <summary>The content from the given place, or from the beginning (<paramref name="begins"/> is 0) when that is not possible.</summary>
    Stream Open(Photo photo, long from, out long begins);

    /// <summary>Null when the source answers, otherwise what the user should do.</summary>
    string? WhatIsMissing();

    /// <summary>Ends a call that waits for the device; the only method that may run at the same time as another.</summary>
    void Interrupt();
}

internal sealed class PhotoSourceException : IOException
{
    public PhotoSourceException(string message, Exception inner) : base(message, inner) { }
}

internal static class PhotoFiles
{
    private static readonly HashSet<string> Extensions = new(StringComparer.OrdinalIgnoreCase)
    {
        ".jpg", ".jpeg", ".png", ".gif", ".heic", ".heif", ".webp", ".avif", ".tif", ".tiff", ".raw", ".cr2", ".cr3", ".nef", ".arw", ".dng", ".orf", ".rw2", ".raf",
        ".mp4", ".mov", ".m4v", ".3gp", ".avi", ".mkv", ".mts", ".m2ts", ".webm"
    };

    public static bool Contains(string name) => Extensions.Contains(Path.GetExtension(name));
}

/// <summary>A memory card, a camera with a letter, or any folder.</summary>
internal sealed class FolderPhotos : IPhotoSource
{
    private readonly string _folder;
    public FolderPhotos(string folder) => _folder = folder;

    public string Name => _folder;
    public bool MayConvert => false;

    public List<Photo> List(Action<int> found, CancellationToken cancel)
    {
        var photos = new List<Photo>();
        var stack = new Stack<string>();
        stack.Push(_folder);
        while (stack.Count > 0)
        {
            cancel.ThrowIfCancellationRequested();
            string folder = stack.Pop();
            foreach (var e in DirectoryReader.TryRead(folder))
            {
                string path = Path.Combine(folder, e.Name);
                if (e.IsDirectory) { if (!e.IsLink) stack.Push(path); }
                else if (PhotoFiles.Contains(e.Name)) photos.Add(new Photo { Path = path, Name = e.Name, Size = e.Size, Modified = e.Modified });
            }
            found(photos.Count);
        }
        photos.Sort((a, b) => string.CompareOrdinal(a.Path, b.Path));
        return photos;
    }

    public Stream Open(Photo photo, long from, out long begins)
    {
        try
        {
            var stream = new FileStream(SafeCopy.Long(photo.Path), FileMode.Open, FileAccess.Read, FileShare.Read, 1, FileOptions.SequentialScan);
            stream.Position = begins = from;
            return stream;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { throw new PhotoSourceException(ex.Message, ex); }
    }

    public string? WhatIsMissing() => Directory.Exists(_folder) ? null : T("The disk with the photos is not there. Connect it and copying goes on.");
    public void Interrupt() { }
    public void Dispose() { }
}

/// <summary>An iPhone, a phone with Android or a camera connected with a cable.</summary>
internal sealed class PhonePhotos : IPhotoSource
{
    private static readonly string[] PhotoFolders = { "DCIM", "Pictures", "Movies" };

    private readonly PortableDevices.Device _device;
    private PortableDevices.Connection? _connection;

    public PhonePhotos(PortableDevices.Device device) => _device = device;

    public string Name => _device.Name;
    public bool MayConvert => true;

    private PortableDevices.Connection Connect() => _connection ??= new PortableDevices.Connection(_device.Id);

    public List<Photo> List(Action<int> found, CancellationToken cancel)
    {
        try
        {
            var phone = Connect();
            var photos = new List<Photo>();
            var stack = new Stack<(string Id, string Path)>();
            foreach (var storage in phone.Read(PortableDevices.Connection.Root).Where(e => e.IsFolder).ToList())
            {
                // The whole memory of a phone holds thousands of small pictures of its programs, so only the folders with photos are read
                var top = phone.Read(storage.Id).ToList();
                var named = top.Where(e => e.IsFolder && PhotoFolders.Contains(e.Name, StringComparer.OrdinalIgnoreCase)).ToList();
                foreach (var e in named.Count > 0 ? named : top.Where(e => e.IsFolder)) stack.Push((e.Id, $"{storage.Name}/{e.Name}"));
                if (named.Count == 0) Take(top.Where(e => !e.IsFolder), storage.Name);
            }
            while (stack.Count > 0)
            {
                var (id, path) = stack.Pop();
                var files = new List<PortableDevices.Entry>();
                foreach (var e in phone.Read(id))
                {
                    cancel.ThrowIfCancellationRequested();
                    if (!e.IsFolder) files.Add(e);
                    else if (!e.Name.StartsWith(".", StringComparison.Ordinal)) stack.Push((e.Id, path + "/" + e.Name)); // thumbnails and the bin of Android begin with a dot
                    if (files.Count % 25 == 0) found(photos.Count + files.Count);
                }
                Take(files, path);
                found(photos.Count);
            }
            photos.Sort((a, b) => string.CompareOrdinal(a.Path, b.Path));
            return photos;

            void Take(IEnumerable<PortableDevices.Entry> files, string folder) =>
                photos.AddRange(files.Where(f => PhotoFiles.Contains(f.Name) && !f.Name.StartsWith(".", StringComparison.Ordinal))
                    .Select(f => new Photo { Path = folder + "/" + f.Name, Id = f.Id, Name = f.Name, Size = f.Size, Modified = f.Modified }));
        }
        catch (IOException ex) { throw Lost(ex); }
    }

    public Stream Open(Photo photo, long from, out long begins)
    {
        try { return Connect().Open(photo.Id, from, out begins); }
        catch (IOException ex) { throw Lost(ex); }
    }

    /// <summary>After an error the connection is made anew, because a phone may have been unplugged and come back.</summary>
    private static PhotoSourceException Lost(IOException ex) => new(ex.Message, ex);

    public string? WhatIsMissing()
    {
        Close();
        if (PortableDevices.List().All(d => d.Id != _device.Id)) return T("The phone is not connected. Plug it in and copying goes on.");
        try
        {
            // A locked phone is there, but shows no storage
            return Connect().Read(PortableDevices.Connection.Root).Any(e => e.IsFolder) ? null : T("Unlock the phone and tap “Trust” if it asks.");
        }
        catch (IOException) { return T("Unlock the phone and tap “Trust” if it asks."); }
    }

    public void Interrupt() => _connection?.Interrupt();

    private void Close()
    {
        _connection?.Dispose();
        _connection = null;
    }

    public void Dispose() => Close();
}
