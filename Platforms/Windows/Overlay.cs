using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Windows.Forms;

namespace ApplePointer;

internal sealed class Overlay : NativeWindow, IDisposable
{
    private readonly nint dc;
    private Bitmap? bitmap;
    private nint dib, original;
    private nint lastAbove;
    private bool visible;

    public Rectangle Bounds { get; private set; }
    public Rectangle InkBounds { get; private set; }

    public Overlay()
    {
        CreateHandle(new CreateParams
        {
            Caption = "ApplePointer Overlay",
            Style = Native.Popup | Native.Disabled,
            ExStyle = Native.NoActivate | Native.Layered | Native.Transparent | Native.ToolWindow | Native.TopMost
        });
        dc = Native.CreateCompatibleDC(0);
        Native.SetWindowDisplayAffinity(Handle, 0x11);
    }

    public void Hide()
    {
        if (visible)
            Native.ShowWindow(Handle, 0);
        visible = false;
        lastAbove = 0;
        Bounds = Rectangle.Empty;
        InkBounds = Rectangle.Empty;
    }

    public bool Draw(Frame frame, Point raw, Rectangle monitor, Settings settings, float dpi)
    {
        if (frame.Alpha <= 0.012f)
        {
            Hide();
            return true;
        }

        var pad = 5 * dpi + 21 * frame.Scale;
        var origin = new Point((int)Math.Floor(frame.X - frame.Width / 2 - pad),
            (int)Math.Floor(frame.Y - frame.Height / 2 - pad));
        var size = new Size((int)Math.Ceiling(frame.X + frame.Width / 2 + pad) - origin.X,
            (int)Math.Ceiling(frame.Y + frame.Height / 2 + pad) - origin.Y);
        if (!EnsureBitmap(size))
            return false;

        using (var graphics = Graphics.FromImage(bitmap!))
        {
            graphics.Clear(Color.Transparent);
            graphics.SmoothingMode = SmoothingMode.AntiAlias;
            graphics.TranslateTransform(-origin.X, -origin.Y);
            Paint(graphics, frame, raw, monitor, settings, dpi);
        }

        var blend = new Native.Blend { ConstantAlpha = 255, AlphaFormat = 1 };
        Point source = default;
        if (!Native.UpdateLayeredWindow(Handle, 0, ref origin, ref size, dc, ref source, 0, ref blend, 2))
            return false;
        if (!visible)
            Native.ShowWindow(Handle, 4);
        var above = VisibleWindowAbove(Handle);
        if (!visible || (above != 0 && above != lastAbove))
        {
            Native.SetWindowPos(Handle, -1, 0, 0, 0, 0, Native.TopMostNoActivate);
            Native.SetWindowPos(Handle, 0, 0, 0, 0, 0, Native.TopMostNoActivate);
            lastAbove = VisibleWindowAbove(Handle);
        }
        visible = true;
        Bounds = new Rectangle(origin, size);
        InkBounds = ComputeInkBounds(frame, monitor, dpi);
        return true;
    }

    private static nint VisibleWindowAbove(nint handle)
    {
        var current = Native.GetWindow(handle, Native.GwHwndPrev);
        for (var step = 0; current != 0 && step < 64; step++)
        {
            if (Native.IsWindowVisible(current))
                return current;
            current = Native.GetWindow(current, Native.GwHwndPrev);
        }
        return 0;
    }

    private static Rectangle ComputeInkBounds(Frame frame, Rectangle monitor, float dpi)
    {
        var hasShape = frame.Dot || frame.Morph >= 0.015f;
        var left = hasShape ? frame.X - frame.Width / 2 : frame.X;
        var right = hasShape ? frame.X + frame.Width / 2 : frame.X;
        var top = hasShape ? frame.Y - frame.Height / 2 : frame.Y;
        var bottom = hasShape ? frame.Y + frame.Height / 2 : frame.Y;
        if (!frame.Dot && frame.Morph < 0.985f)
        {
            var anchored = frame.Glyph is Glyph.Arrow or Glyph.Hand;
            if (anchored)
            {
                var flipX = frame.X + 16 * frame.Scale >= monitor.Right;
                var flipY = frame.Y + 20 * frame.Scale >= monitor.Bottom;
                var minX = (frame.Glyph == Glyph.Hand ? -3f : 0f) * frame.Scale;
                var maxX = 16f * frame.Scale;
                var maxY = 20f * frame.Scale;
                left = Math.Min(left, frame.X + (flipX ? -maxX : minX));
                right = Math.Max(right, frame.X + (flipX ? -minX : maxX));
                top = Math.Min(top, frame.Y + (flipY ? -maxY : 0));
                bottom = Math.Max(bottom, frame.Y + (flipY ? 0 : maxY));
            }
            else
            {
                var extent = 12f * frame.Scale;
                left = Math.Min(left, frame.X - extent);
                right = Math.Max(right, frame.X + extent);
                top = Math.Min(top, frame.Y - extent);
                bottom = Math.Max(bottom, frame.Y + extent);
            }
        }
        var stroke = (int)Math.Ceiling(2 * dpi);
        return Rectangle.FromLTRB((int)Math.Floor(left) - stroke, (int)Math.Floor(top) - stroke,
            (int)Math.Ceiling(right) + stroke, (int)Math.Ceiling(bottom) + stroke);
    }

    private bool EnsureBitmap(Size size)
    {
        if (bitmap is not null && bitmap.Width >= size.Width && bitmap.Height >= size.Height)
            return true;
        if (dc == 0)
            return false;
        ReleaseBitmap();
        var width = (size.Width + 63) / 64 * 64;
        var height = (size.Height + 63) / 64 * 64;
        var info = new Native.BitmapInfo
        {
            Size = Marshal.SizeOf<Native.BitmapInfo>(),
            Width = width,
            Height = -height,
            Planes = 1,
            BitCount = 32
        };
        dib = Native.CreateDIBSection(dc, ref info, 0, out var bits, 0, 0);
        if (dib == 0 || bits == 0)
            return false;
        original = Native.SelectObject(dc, dib);
        if (original == 0 || original == -1)
            return false;
        bitmap = new Bitmap(width, height, width * 4, PixelFormat.Format32bppPArgb, bits);
        return true;
    }

    private void ReleaseBitmap()
    {
        bitmap?.Dispose();
        bitmap = null;
        if (original != 0 && original != -1)
            Native.SelectObject(dc, original);
        if (dib != 0)
            Native.DeleteObject(dib);
        original = dib = 0;
    }

    private static Color Gray(double brightness, double alpha)
    {
        var gray = (int)Math.Clamp(Math.Round(brightness * 255), 0, 255);
        return Color.FromArgb((int)Math.Clamp(Math.Round(alpha * 255), 0, 255), gray, gray, gray);
    }

    private static void Paint(Graphics graphics, Frame frame, Point raw, Rectangle monitor, Settings settings, float dpi)
    {
        var contrast = settings.HighContrast || SystemInformation.HighContrast;
        var tint = contrast ? (frame.Dark < 0.5 ? 0 : 1) : 0.08 + 0.87 * frame.Dark;
        var edge = 1 - tint;
        var shapeAlpha = frame.Alpha * (frame.Dot ? 1 : frame.Morph);
        var glyphAlpha = frame.Alpha * (1 - frame.Morph);
        if (shapeAlpha > 0.003)
        {
            var rectangle = new RectangleF(frame.X - frame.Width / 2, frame.Y - frame.Height / 2,
                frame.Width, frame.Height);
            using var shape = Rounded(rectangle, frame.Radius);
            var fill = frame.Kind == Kind.Beam ? 0.90 : frame.Morph > 0.5
                ? (settings.Glass ? 0.25 : 0.33)
                : (settings.Glass ? 0.66 : 0.78);
            if (frame.Dot && frame.Morph < 0.5)
                fill *= settings.DotOpacity;
            using var material = new SolidBrush(Gray(tint,
                Math.Min(1, fill * settings.Contrast * (contrast ? 1.35 : 1)) * shapeAlpha));
            graphics.FillPath(material, shape);

            if (settings.Glass && settings.Specular && frame.Kind != Kind.Beam)
            {
                var glowRadius = Math.Max(4 * dpi, Math.Min(frame.Width, frame.Height) * 0.82f);
                using var glowEllipse = new GraphicsPath();
                glowEllipse.AddEllipse(raw.X - glowRadius, raw.Y - glowRadius - frame.Height * 0.30f,
                    glowRadius * 2, glowRadius * 2);
                using var glow = new PathGradientBrush(glowEllipse)
                {
                    CenterColor = Gray(1, shapeAlpha * 0.31),
                    SurroundColors = [Color.FromArgb(0, Color.White)]
                };
                var clip = graphics.Save();
                graphics.SetClip(shape);
                graphics.FillPath(glow, glowEllipse);
                graphics.Restore(clip);
            }

            using var stroke = new Pen(Gray(edge, shapeAlpha * (contrast ? 1 : frame.Morph > 0.5 ? 0.42 : 0.86)),
                (frame.Kind == Kind.Lift ? 1.6f : 1) * dpi);
            graphics.DrawPath(stroke, shape);
            if (frame.Dot && settings.CenterDot && frame.Morph < 0.75)
            {
                using var center = new SolidBrush(Gray(edge, shapeAlpha * (1 - frame.Morph)));
                var dot = 2.8f * frame.Scale;
                graphics.FillEllipse(center, frame.X - dot / 2, frame.Y - dot / 2, dot, dot);
            }
            if (frame.Kind == Kind.Slider && frame.Morph > 0.5f)
                PaintChevrons(graphics, frame, Gray(tint, shapeAlpha * 0.9), dpi);
        }
        if (!frame.Dot && glyphAlpha > 0.003)
            PaintGlyph(graphics, frame, monitor, tint, edge, glyphAlpha);
    }

    private static GraphicsPath Rounded(RectangleF rect, float radius)
    {
        var d = Math.Max(0.2f, Math.Min(Math.Min(rect.Width, rect.Height), radius * 2));
        var shape = new GraphicsPath();
        shape.AddArc(rect.Left, rect.Top, d, d, 180, 90);
        shape.AddArc(rect.Right - d, rect.Top, d, d, 270, 90);
        shape.AddArc(rect.Right - d, rect.Bottom - d, d, d, 0, 90);
        shape.AddArc(rect.Left, rect.Bottom - d, d, d, 90, 90);
        shape.CloseFigure();
        return shape;
    }

    private static void PaintChevrons(Graphics graphics, Frame frame, Color color, float dpi)
    {
        var vertical = frame.Height > frame.Width;
        var half = (vertical ? frame.Height : frame.Width) / 2;
        if (half < 10 * dpi)
            return;
        var state = graphics.Save();
        graphics.TranslateTransform(frame.X, frame.Y);
        if (vertical)
            graphics.RotateTransform(90);
        using var pen = new Pen(color, 1.4f * dpi) { LineJoin = LineJoin.Round };
        foreach (var side in new[] { -1, 1 })
            graphics.DrawLines(pen, new PointF[] {
                new(side * (half - 9 * dpi), -3 * dpi), new(side * (half - 5 * dpi), 0),
                new(side * (half - 9 * dpi), 3 * dpi)
            });
        graphics.Restore(state);
    }

    private static void PaintGlyph(Graphics graphics, Frame frame, Rectangle monitor, double tint, double edge, double alpha)
    {
        var state = graphics.Save();
        graphics.TranslateTransform(frame.X, frame.Y);
        var anchored = frame.Glyph is Glyph.Arrow or Glyph.Hand;
        var scaleX = anchored && frame.X + 16 * frame.Scale >= monitor.Right ? -frame.Scale : frame.Scale;
        var scaleY = anchored && frame.Y + 20 * frame.Scale >= monitor.Bottom ? -frame.Scale : frame.Scale;
        graphics.ScaleTransform(scaleX, scaleY);
        using var outline = new Pen(Gray(edge, alpha * 0.96), 1.4f) { LineJoin = LineJoin.Round };
        using var fill = new SolidBrush(Gray(tint, alpha * 0.96));
        if (frame.Glyph == Glyph.Arrow || frame.Glyph == Glyph.Hand)
        {
            using var path = new GraphicsPath();
            if (frame.Glyph == Glyph.Arrow)
                path.AddPolygon(new PointF[] { new(0, 0), new(15, 13), new(8.6f, 13.6f), new(4.4f, 19.5f) });
            else
                path.AddPolygon(new PointF[] { new(0, 0), new(3, 0), new(3, 8), new(6, 5),
                    new(12, 7), new(13, 12), new(9, 20), new(3, 20), new(-3, 10), new(-1, 8), new(0, 10) });
            graphics.FillPath(fill, path);
            graphics.DrawPath(outline, path);
        }
        else
        {
            using var backing = new Pen(Gray(edge, alpha * 0.95), 3.8f) { LineJoin = LineJoin.Round, StartCap = LineCap.Round, EndCap = LineCap.Round };
            using var ink = new Pen(Gray(tint, alpha * 0.98), 1.9f) { LineJoin = LineJoin.Round, StartCap = LineCap.Round, EndCap = LineCap.Round };
            using var path = GlyphLine(graphics, frame.Glyph);
            graphics.DrawPath(backing, path);
            graphics.DrawPath(ink, path);
        }
        graphics.Restore(state);
    }

    private static GraphicsPath GlyphLine(Graphics graphics, Glyph kind)
    {
        var path = new GraphicsPath();
        void Line(float x1, float y1, float x2, float y2)
        {
            path.StartFigure();
            path.AddLine(x1, y1, x2, y2);
        }
        void DoubleArrow()
        {
            Line(-10, 0, 10, 0);
            Line(-10, 0, -6, -4);
            Line(-10, 0, -6, 4);
            Line(10, 0, 6, -4);
            Line(10, 0, 6, 4);
        }
        switch (kind)
        {
            case Glyph.Beam:
                Line(0, -12, 0, 12);
                Line(-4, -12, 4, -12);
                Line(-4, 12, 4, 12);
                break;
            case Glyph.Cross:
            case Glyph.Move:
                Line(-9, 0, 9, 0);
                Line(0, -9, 0, 9);
                if (kind == Glyph.Move)
                {
                    Line(-9, 0, -5, -4);
                    Line(9, 0, 5, 4);
                    Line(0, -9, 4, -5);
                    Line(0, 9, -4, 5);
                }
                break;
            case Glyph.Forbidden:
                path.AddEllipse(-7, -7, 14, 14);
                Line(-5, -5, 5, 5);
                break;
            default:
                graphics.RotateTransform(kind switch
                {
                    Glyph.Vertical => 90,
                    Glyph.DiagonalNWSE => 45,
                    Glyph.DiagonalNESW => -45,
                    _ => 0
                });
                DoubleArrow();
                break;
        }
        return path;
    }

    public void Dispose()
    {
        Hide();
        ReleaseBitmap();
        if (dc != 0)
            Native.DeleteDC(dc);
        DestroyHandle();
    }
}
