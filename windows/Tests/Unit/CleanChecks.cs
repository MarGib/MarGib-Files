using System.Drawing;
using System.Drawing.Imaging;
using System.Text;
using MarGibFiles.Services;

namespace MarGibFiles.Tests;

/// <summary>What may be in the copy of a photo for somebody else, and what may not.</summary>
internal static class CleanChecks
{
    /// <summary>Orientation, camera, date, and a place on Crete.</summary>
    private static byte[] Data()
    {
        var (made, data) = (new MemoryStream(), new MemoryStream());
        const int dataAt = 200;
        void Number(int n, int size) => made.Write(BitConverter.GetBytes(n), 0, size);
        int Put(byte[] bytes) { data.Write(bytes, 0, bytes.Length); return dataAt + (int)data.Length - bytes.Length; }
        int Text(string text) => Put(Encoding.ASCII.GetBytes(text));
        int Degrees(params int[] parts) => Put(parts.SelectMany(BitConverter.GetBytes).ToArray());
        void Table(params (int Id, int Kind, int Count, int Value)[] entries)
        {
            Number(entries.Length, 2);
            foreach (var (id, kind, count, value) in entries) { Number(id, 2); Number(kind, 2); Number(count, 4); Number(value, 4); }
            Number(0, 4);
        }
        int camera = Text("SecretCam\0\0\0"), date = Text("2026:07:14 12:30:00\0"), zone = Text("+03:00\0\0");
        int north = Degrees(35, 1, 16, 1, 0, 1), east = Degrees(23, 1, 32, 1, 0, 1);
        made.Write(Encoding.ASCII.GetBytes("II*\0"), 0, 4);
        Number(8, 4);
        const int first = 8 + 2 + 4 * 12 + 4;
        Table((0x010F, 2, 10, camera), (0x0112, 3, 1, 6), (0x8769, 4, 1, first), (0x8825, 4, 1, first + 30));
        Table((0x9003, 2, 20, date), (0x9011, 2, 7, zone));
        Table((1, 2, 2, 'N'), (2, 5, 3, north), (3, 2, 2, 'E'), (4, 5, 3, east));
        made.SetLength(dataAt);
        return made.ToArray().Concat(data.ToArray()).ToArray();
    }

    private static byte[] Picture(int width, int height, ImageFormat format)
    {
        using var picture = new Bitmap(width, height, PixelFormat.Format32bppArgb);
        using (var g = Graphics.FromImage(picture)) { g.Clear(Color.SteelBlue); g.FillRectangle(Brushes.Red, 0, 0, width / 2, height / 2); }
        var made = new MemoryStream();
        picture.Save(made, format);
        return made.ToArray();
    }

    /// <summary>A photo as a phone makes it: with its data, a comment, and a film behind the end.</summary>
    private static byte[] Photo()
    {
        var jpeg = Picture(64, 40, ImageFormat.Jpeg);
        int head = 4 + (jpeg[4] << 8 | jpeg[5]);
        byte[] Segment(byte mark, byte[] data) => new byte[] { 0xFF, mark, (byte)(data.Length + 2 >> 8), (byte)(data.Length + 2) }.Concat(data).ToArray();
        return jpeg.Take(head).Concat(Segment(0xE1, Encoding.ASCII.GetBytes("Exif\0\0").Concat(Data()).ToArray())).Concat(Segment(0xE1, Encoding.ASCII.GetBytes("http://ns.adobe.com/xap/1.0/\0SECRET")))
            .Concat(Segment(0xFE, Encoding.ASCII.GetBytes("SECRET"))).Concat(jpeg.Skip(head)).Concat(Encoding.ASCII.GetBytes("SECRET film")).ToArray();
    }

    private static bool Has(byte[] bytes, string text) => Encoding.GetEncoding(28591).GetString(bytes).IndexOf(text, StringComparison.Ordinal) >= 0;

    private static string Points(byte[] bytes)
    {
        using var picture = new Bitmap(new MemoryStream(bytes));
        var text = new StringBuilder();
        for (int y = 0; y < picture.Height; y++) for (int x = 0; x < picture.Width; x++) text.Append(picture.GetPixel(x, y).ToArgb().ToString("x8"));
        return text.ToString();
    }

    public static void KeepsOnlyThePictureTheDateAndHowItWasHeld()
    {
        var photo = Photo();
        Check.True(CleanCopy.HasPlace(CleanCopy.DataOf(photo)), "the example has a place");
        var copy = CleanCopy.Of(photo)!;
        Check.True(!CleanCopy.HasPlace(CleanCopy.DataOf(copy)), "no place");
        Check.True(!Has(copy, "Secret") && !Has(copy, "SECRET"), "nothing else");
        Check.True(Has(copy, "+03:00") && Has(copy, "2026:07:14 12:30:00"), "the date");
        Check.Same(Points(photo), Points(copy));
        using (var picture = new Bitmap(new MemoryStream(copy))) Check.Same(6, picture.GetPropertyItem(0x0112).Value[0]);
        // Once more there is nothing left to take away
        Check.True(CleanCopy.Of(copy)!.SequenceEqual(copy), "the same again");
    }

    public static void DataForAPhotoThatWasMadeAnew()
    {
        var jpeg = Picture(40, 64, ImageFormat.Jpeg);
        var whole = CleanCopy.WithData(jpeg, Data(), isAll: true);
        Check.True(CleanCopy.HasPlace(CleanCopy.DataOf(whole)), "all of it");
        using (var picture = new Bitmap(new MemoryStream(whole))) Check.Same(1, picture.GetPropertyItem(0x0112).Value[0], "turned only once");
        var clean = CleanCopy.WithData(jpeg, Data(), isAll: false);
        Check.True(Has(clean, "2026:07:14") && !Has(clean, "Secret") && !CleanCopy.HasPlace(CleanCopy.DataOf(clean)), "only the date");
        Check.Same(Points(jpeg), Points(clean));
    }

    public static void DamagedFilesAreRefused()
    {
        var (photo, png) = (Photo(), Picture(24, 24, ImageFormat.Png));
        foreach (var whole in new[] { photo, png })
        {
            int end = whole == photo ? whole.Length - 14 : whole.Length;
            for (int length = 0; length < end; length++) Check.True(CleanCopy.Of(whole.Take(length).ToArray()) == null, $"cut at {length}");
            var random = new Random(1);
            for (int i = 0; i < 4000; i++)
            {
                var bytes = (byte[])whole.Clone();
                for (int n = 0; n < 3; n++) bytes[random.Next(bytes.Length)] = (byte)random.Next(256);
                CleanCopy.IsMoving(bytes);
                CleanCopy.HasPlace(CleanCopy.DataOf(bytes));
                if (CleanCopy.Of(bytes) is not { } copy || !Has(copy, "SecretCam")) continue;
                // Data of the camera that call themselves a table are data for the picture
                bool isTable = Enumerable.Range(0, bytes.Length - 10).Any(k => bytes[k] == 0xFF && bytes[k + 1] is >= 0xC0 and <= 0xDF && Has(bytes.Skip(k + 4).Take(4).ToArray(), "Exif"));
                Check.True(isTable, $"the camera stayed, {i}");
            }
        }
        Check.True(CleanCopy.Of(Encoding.GetEncoding(28591).GetBytes("RIFF\xFF\xFF\xFF\xFFWEBPVP8 ")) == null, "WebP");
    }

    public static void PngKeepsOnlyWhatIsSeen()
    {
        var png = Picture(24, 24, ImageFormat.Png);
        byte[] Chunk(string name, byte[] data) => new byte[] { 0, 0, (byte)(data.Length >> 8), (byte)data.Length }.Concat(Encoding.ASCII.GetBytes(name)).Concat(data).Concat(new byte[4]).ToArray();
        byte[] With(byte[] chunk) => png.Take(33).Concat(chunk).Concat(png.Skip(33)).ToArray();
        var copy = CleanCopy.Of(With(Chunk("tEXt", Encoding.ASCII.GetBytes("Author\0SECRET"))))!;
        Check.True(!Has(copy, "SECRET"), "no words");
        Check.Same(Points(png), Points(copy));
        // It would lie on its side without its data, so it has to be made anew
        Check.True(CleanCopy.Of(With(Chunk("eXIf", Data()))) == null, "turned");
        Check.True(CleanCopy.HasPlace(CleanCopy.DataOf(With(Chunk("eXIf", Data())))), "a place in a PNG");
    }
}
