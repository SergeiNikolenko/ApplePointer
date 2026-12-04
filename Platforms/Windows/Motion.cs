using System;
using System.Drawing;

namespace ApplePointer;

internal enum Kind { Highlight, Beam, Lift, Slider }
internal enum Glyph { Arrow, Beam, Hand, Cross, Horizontal, Vertical, DiagonalNWSE, DiagonalNESW, Move, Forbidden }
internal sealed record Target(RectangleF Bounds, Kind Kind);
internal sealed record Frame(float X, float Y, float Width, float Height, float Radius, float Morph,
    float Alpha, float Dark, float Scale, Glyph Glyph, bool Dot, Kind? Kind);

internal sealed class Motion
{
    private sealed class Spring(double value)
    {
        private double position = value;
        private double velocity;

        public void Reset(double target)
        {
            position = target;
            velocity = 0;
        }

        public float Step(double goal, double dt, double response, bool reduced)
        {
            if (reduced)
                Reset(goal);
            var omega = 2 * Math.PI / response;
            var decay = Math.Exp(-omega * dt);
            var offset = position - goal;
            var b = velocity + omega * offset;
            position = goal + decay * (offset + b * dt);
            velocity = decay * (velocity - omega * b * dt);
            return (float)position;
        }
    }

    private readonly Spring x = new(0), y = new(0), width = new(19), height = new(19),
        radius = new(9.5), shape = new(0), press = new(1), alpha = new(1), luma = new(0), find = new(1);
    private double last = double.NaN, elapsed, speed, reversal = double.NegativeInfinity, findUntil;
    private int direction, reversals;
    private Point raw;

    public void Reset() => last = double.NaN;

    public (bool Moved, bool Fast, bool Jump, double Distance) Sample(double now, Point point, float dpi, Settings settings)
    {
        var dx = (point.X - (double)raw.X) / dpi;
        var dy = (point.Y - (double)raw.Y) / dpi;
        var distance = Math.Sqrt(dx * dx + dy * dy);
        var jump = double.IsNaN(last) || distance > 240 || now - last > 0.25;
        elapsed = jump ? 0.016 : Math.Clamp(now - last, 0.001, 0.05);
        speed = jump ? 0 : speed * 0.75 + 0.25 * distance / elapsed;
        if (jump)
        {
            x.Reset(point.X);
            y.Reset(point.Y);
            shape.Reset(0);
            alpha.Reset(1);
            direction = reversals = 0;
            findUntil = double.NegativeInfinity;
            find.Reset(1);
        }
        else if (settings.ShakeToFind && Math.Abs(dx) > 6 && Math.Abs(dx) > Math.Abs(dy) * 1.5)
        {
            var next = Math.Sign(dx);
            if (direction != 0 && next != direction)
            {
                reversals = now - reversal < 0.14 ? reversals + 1 : 1;
                reversal = now;
                if (reversals >= 6)
                    findUntil = now + 0.55;
            }
            direction = next;
        }
        last = now;
        raw = point;
        return (jump || distance > 0, settings.Inertia && speed > 1000, jump, distance);
    }

    public Frame Render(Target? target, Glyph glyph, bool pressed, bool hidden, bool dark, bool reduced,
        float dpi, Settings settings)
    {
        var finding = last < findUntil;
        if (finding)
            target = null;
        var size = dpi * (settings.Dot ? Math.Clamp(settings.DotSize, 0.5, 2) : Math.Clamp(settings.ArrowSize, 1, 2));
        var w = 19 * size;
        var h = w;
        var r = w / 2;
        double gx = raw.X;
        double gy = raw.Y;
        if (target is { } hit)
        {
            var bounds = hit.Bounds;
            var beam = hit.Kind == Kind.Beam;
            var lift = hit.Kind == Kind.Lift;
            var cx = bounds.X + bounds.Width / 2;
            var cy = bounds.Y + bounds.Height / 2;
            var slip = lift ? 0.055 : 0.09;
            w = beam ? 3 * size : bounds.Width + (lift ? 8 : 6) * dpi;
            h = beam ? Math.Clamp(bounds.Height, 24 * dpi, 100 * dpi) : bounds.Height + (lift ? 8 : 4) * dpi;
            r = beam ? w / 2 : hit.Kind == Kind.Slider ? h / 2 : Math.Min(Math.Min(w, h) / 2, 12 * dpi);
            gx = beam ? raw.X : cx + Math.Clamp((raw.X - cx) * slip, -12 * dpi, 12 * dpi);
            gy = beam ? cy : cy + Math.Clamp((raw.Y - cy) * slip, -10 * dpi, 10 * dpi);
        }
        float Step(Spring spring, double goal, double response) => spring.Step(goal, elapsed, response, reduced);
        var scale = Step(press, pressed ? 0.9 : 1, 0.11) * Step(find, finding ? 2.4 : 1, 0.2);
        return new Frame(
            Step(x, gx, target is null ? 0.017 : 0.14), Step(y, gy, target is null ? 0.017 : 0.14),
            Step(width, w, 0.175) * scale, Step(height, h, 0.175) * scale, Step(radius, r, 0.175) * scale,
            Step(shape, target is null ? 0 : 1, 0.175), Step(alpha, hidden ? 0 : 1, hidden ? 0.32 : 0.16),
            Step(luma, dark ? 1 : 0, 0.3), (float)size * scale, glyph, settings.Dot && glyph == Glyph.Arrow, target?.Kind);
    }
}
