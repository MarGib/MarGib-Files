using System;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Effects;
using System.Windows.Media.Media3D;
using Color = System.Windows.Media.Color;
using Point = System.Windows.Point;

namespace MarGibFiles.Controls;

/// <summary>
/// An open book with a leaf that rolls over, drawn by the graphics card with shared/reader/page.hlsl. What lies below it
/// looks the same as the book that <see cref="SpreadView"/> draws when nothing moves.
/// </summary>
internal sealed class RollEffect : ShaderEffect
{
    private static readonly Uri Shader = new("pack://application:,,,/MarGibFiles;component/Assets/page.ps");

    /// <summary>The pages below on the left and on the right, then the front and the back of the leaf.</summary>
    public static readonly DependencyProperty[] Pages = { Page("Left", 0), Page("Right", 1), Page("Front", 2), Page("Back", 3) };

    public static readonly DependencyProperty Room = Number("Room", typeof(Point), 0), Origin = Number("Origin", typeof(Point), 1), Size = Number("Size", typeof(Point), 2),
        Normal = Number("Normal", typeof(Point), 3), Roll = Number("Roll", typeof(Point), 4), About = Number("About", typeof(Point4D), 5), Paper = Number("Paper", typeof(Color), 6);

    /// <summary>The card said no to it while it was drawing.</summary>
    public static bool HasFailed { get; private set; }

    /// <summary>It needs a graphics card, which a computer seen from far away may not have.</summary>
    public static bool CanRun => !HasFailed && RenderCapability.IsPixelShaderVersionSupported(3, 0);

    static RollEffect() => PixelShader.InvalidPixelShaderEncountered += (_, _) => HasFailed = true;

    public RollEffect()
    {
        // Its own: a shader knows every effect that uses it, so a shared one would keep the pages of all closed books in memory
        PixelShader = new PixelShader { UriSource = Shader };
        foreach (var page in Pages) UpdateShaderValue(page);
        foreach (var number in new[] { Room, Origin, Size, Normal, Roll, About, Paper }) UpdateShaderValue(number);
    }

    private static DependencyProperty Page(string name, int register) => RegisterPixelShaderSamplerProperty(name, typeof(RollEffect), register);

    private static DependencyProperty Number(string name, Type type, int register) =>
        DependencyProperty.Register(name, type, typeof(RollEffect), new UIPropertyMetadata(Activator.CreateInstance(type), PixelShaderConstantCallback(register)));
}
