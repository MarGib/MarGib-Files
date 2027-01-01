using System.Text;
using MarGibFiles.Services;

namespace MarGibFiles.Tests;

/// <summary>Films that were copied only in part are told from whole ones, and nothing is said about what is not known.</summary>
internal static class FilmEndChecks
{
    private static byte[] Part(string name, int content, int? size = null)
    {
        int length = size ?? content + 8;
        return new[] { (byte)(length >> 24), (byte)(length >> 16), (byte)(length >> 8), (byte)length }.Concat(Encoding.ASCII.GetBytes(name)).Concat(Enumerable.Repeat((byte)7, content)).ToArray();
    }

    private static byte[] LongPart(string name, int content) =>
        new byte[] { 0, 0, 0, 1 }.Concat(Encoding.ASCII.GetBytes(name)).Concat(new byte[] { 0, 0, 0, 0, 0, 0, (byte)((content + 16) >> 8), (byte)(content + 16) }).Concat(Enumerable.Repeat((byte)7, content)).ToArray();

    private static bool IsCut(params byte[][] parts) => FilmEnd.IsCut(new MemoryStream(parts.SelectMany(p => p).ToArray()));

    public static void Whole()
    {
        Check.True(!IsCut(Part("ftyp", 16), Part("moov", 500), Part("mdat", 9000)), "the header first");
        Check.True(!IsCut(Part("ftyp", 16), Part("mdat", 9000), Part("moov", 500)), "the header last");
        Check.True(!IsCut(Part("ftyp", 16), LongPart("mdat", 9000), Part("moov", 500)), "a long length, as in films over 4 GB");
        Check.True(!IsCut(Part("ftyp", 16), Part("moov", 500), Part("mdat", 9000, size: 0)), "the last part without a length");
        Check.True(!IsCut(Part("ftyp", 16), Part("moov", 500), Part("mdat", 9000), new byte[5000]), "empty place after the end");
    }

    public static void Cut()
    {
        Check.True(IsCut(), "an empty file");
        Check.True(IsCut(new byte[20000]), "only the place was taken");
        Check.True(IsCut(Part("ftyp", 16), Part("moov", 500), Part("mdat", 9000).Take(4000).ToArray()), "it ends within the pictures");
        Check.True(IsCut(Part("ftyp", 16), LongPart("mdat", 9000).Take(4000).ToArray()), "it ends within the pictures, with a long length");
        Check.True(IsCut(Part("ftyp", 16), Part("mdat", 9000), new byte[500]), "the place of the header was not filled");
        Check.True(IsCut(Part("ftyp", 16), Part("mdat", 9000)), "no header");
    }

    public static void Unknown()
    {
        Check.True(!IsCut(new byte[] { 0x1A, 0x45, 0xDF, 0xA3 }, new byte[9000]), "MKV");
        Check.True(!IsCut(Encoding.ASCII.GetBytes("RIFF0000AVI LIST"), new byte[9000]), "AVI");
    }
}
