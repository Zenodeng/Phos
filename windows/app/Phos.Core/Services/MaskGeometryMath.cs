using Phos.Core.Models;

namespace Phos.Core.Services;

public enum MaskTool
{
    Position,
    Paint,
    Erase
}

public static class MaskToolExtensions
{
    public static string Label(this MaskTool tool) => tool switch
    {
        MaskTool.Position => "定位与取样",
        MaskTool.Paint => "添加选区",
        MaskTool.Erase => "擦除选区",
        _ => "定位与取样"
    };

    public static string ShortLabel(this MaskTool tool) => tool switch
    {
        MaskTool.Position => "位置",
        MaskTool.Paint => "涂抹",
        MaskTool.Erase => "橡皮",
        _ => "位置"
    };
}

public enum MaskControlHandle
{
    Move,
    LinearStart,
    LinearEnd,
    Rotate,
    RadialX,
    RadialY,
    Feather
}

public readonly record struct MaskPoint(double X, double Y);
public readonly record struct MaskSize(double Width, double Height);

public static class MaskComponentExtensions
{
    public static Mask AsMask(this MaskComponent comp) => new()
    {
        Id = comp.Id,
        Name = comp.Kind.Label(),
        Kind = comp.Kind,
        Enabled = comp.Enabled,
        Inverted = comp.Inverted,
        X0 = comp.X0,
        Y0 = comp.Y0,
        X1 = comp.X1,
        Y1 = comp.Y1,
        Radius = comp.Radius,
        RadiusX = comp.RadiusX,
        RadiusY = comp.RadiusY,
        RadialAngle = comp.RadialAngle,
        Feather = comp.Feather,
        GradientVersion = comp.GradientVersion,
        Strokes = PhosJson.DeepClone(comp.Strokes),
        SampleRGB = (double[])comp.SampleRGB.Clone(),
        Tolerance = comp.Tolerance,
        LumLow = comp.LumLow,
        LumHigh = comp.LumHigh,
        LumSoft = comp.LumSoft
    };

    public static void ApplyGeometryFrom(this MaskComponent comp, Mask source)
    {
        comp.X0 = source.X0;
        comp.Y0 = source.Y0;
        comp.X1 = source.X1;
        comp.Y1 = source.Y1;
        comp.Radius = source.Radius;
        comp.RadiusX = source.RadiusX;
        comp.RadiusY = source.RadiusY;
        comp.RadialAngle = source.RadialAngle;
        comp.Feather = source.Feather;
        comp.GradientVersion = source.GradientVersion;
    }
}

/// <summary>
/// Faithful 1:1 port of upstream Workflow.swift MaskGeometry &amp; MaskDragSession.
/// Geometry is computed in oriented image pixels (y pointing up), while canvas coordinates have y pointing down.
/// </summary>
public static class MaskGeometryMath
{
    public static MaskPoint Point(double x, double y, MaskSize size) =>
        new(x * size.Width, y * size.Height);

    public static MaskPoint Center(Mask mask, MaskSize size) =>
        mask.Kind == MaskKind.Linear
            ? Point((mask.X0 + mask.X1) * 0.5, (mask.Y0 + mask.Y1) * 0.5, size)
            : Point(mask.X0, mask.Y0, size);

    public static double Angle(Mask mask, MaskSize size)
    {
        if (mask.Kind == MaskKind.Radial) return mask.RadialAngle;
        return Math.Atan2((mask.Y1 - mask.Y0) * size.Height,
                          (mask.X1 - mask.X0) * size.Width) * 180.0 / Math.PI;
    }

    public static double Width(Mask mask, MaskSize size) =>
        double.Hypot((mask.X1 - mask.X0) * size.Width, (mask.Y1 - mask.Y0) * size.Height)
            / Math.Max(Math.Min(size.Width, size.Height), 1.0);

    public static MaskSize Radii(Mask mask, MaskSize size)
    {
        double baseDim = Math.Max(Math.Min(size.Width, size.Height), 1.0);
        double outer = mask.GradientVersion == 1 ? 1.0 : 1.0 + mask.Feather * 0.5;
        return new MaskSize(baseDim * (mask.RadiusX ?? mask.Radius) * outer,
                            baseDim * (mask.RadiusY ?? mask.Radius) * outer);
    }

    public static double InnerRatio(Mask mask) =>
        mask.GradientVersion == 1
            ? Math.Clamp(1.0 - mask.Feather, 0.0, 1.0)
            : Math.Clamp((1.0 - mask.Feather) / (1.0 + mask.Feather * 0.5), 0.0, 1.0);

    public static Mask Ellipse(Mask mask)
    {
        var result = PhosJson.DeepClone(mask);
        if (result.GradientVersion == 1) return result;
        double outer = 1.0 + result.Feather * 0.5;
        result.RadiusX = result.Radius * outer;
        result.RadiusY = result.Radius * outer;
        result.Feather = 1.0 - (1.0 - result.Feather) / outer;
        result.GradientVersion = 1;
        return result;
    }

    public static MaskPoint RotatedPoint(MaskPoint center, double x, double y, double angleDeg)
    {
        double a = angleDeg * Math.PI / 180.0;
        return new MaskPoint(
            center.X + x * Math.Cos(a) - y * Math.Sin(a),
            center.Y + x * Math.Sin(a) + y * Math.Cos(a));
    }

    public static Mask SettingLinear(Mask mask, double? width, double? angleDeg, MaskSize size)
    {
        var result = PhosJson.DeepClone(mask);
        var c = Center(mask, size);
        double a = (angleDeg ?? Angle(mask, size)) * Math.PI / 180.0;
        double shortDim = Math.Min(size.Width, size.Height);
        double half = Math.Max(0.003, width ?? Width(mask, size)) * shortDim * 0.5;
        result.X0 = (c.X - half * Math.Cos(a)) / Math.Max(1.0, size.Width);
        result.Y0 = (c.Y - half * Math.Sin(a)) / Math.Max(1.0, size.Height);
        result.X1 = (c.X + half * Math.Cos(a)) / Math.Max(1.0, size.Width);
        result.Y1 = (c.Y + half * Math.Sin(a)) / Math.Max(1.0, size.Height);
        return result;
    }

    private static MaskPoint ImagePoint(MaskPoint canvasPt, MaskSize size) =>
        new(canvasPt.X, size.Height - canvasPt.Y);

    public static MaskPoint CanvasPoint(MaskPoint imagePt, MaskSize size) =>
        new(imagePt.X, size.Height - imagePt.Y);

    public static Mask Drawing(Mask original, MaskPoint canvasStart, MaskPoint canvasEnd,
                               MaskSize size, bool constrained = false)
    {
        var start = ImagePoint(canvasStart, size);
        var end = ImagePoint(canvasEnd, size);
        var result = PhosJson.DeepClone(original);
        result.GradientVersion = 1;
        double w = Math.Max(1.0, size.Width), h = Math.Max(1.0, size.Height);
        if (original.Kind == MaskKind.Linear)
        {
            double dx = end.X - start.X, dy = end.Y - start.Y;
            if (constrained)
            {
                double len = double.Hypot(dx, dy);
                double snap = Math.Round(Math.Atan2(dy, dx) / (Math.PI / 4.0)) * (Math.PI / 4.0);
                dx = Math.Cos(snap) * len;
                dy = Math.Sin(snap) * len;
            }
            result.X0 = start.X / w;
            result.Y0 = start.Y / h;
            result.X1 = (start.X + dx) / w;
            result.Y1 = (start.Y + dy) / h;
        }
        else
        {
            result.X0 = start.X / w;
            result.Y0 = start.Y / h;
            double baseDim = Math.Max(1.0, Math.Min(w, h));
            double rx = Math.Abs(end.X - start.X) / baseDim;
            double ry = Math.Abs(end.Y - start.Y) / baseDim;
            if (constrained)
            {
                rx = Math.Max(rx, ry);
                ry = rx;
            }
            result.RadiusX = Math.Clamp(rx, 0.003, 4.0);
            result.RadiusY = Math.Clamp(ry, 0.003, 4.0);
            result.Radius = Math.Max(result.RadiusX.Value, result.RadiusY.Value);
            result.RadialAngle = 0.0;
        }
        return result;
    }

    public static Mask Dragging(Mask original, MaskControlHandle control,
                                MaskPoint canvasStart, MaskPoint canvasEnd,
                                MaskSize size, bool constrained = false)
    {
        var start = ImagePoint(canvasStart, size);
        var end = ImagePoint(canvasEnd, size);
        var result = PhosJson.DeepClone(original);
        double dx = end.X - start.X, dy = end.Y - start.Y;
        var c = Center(original, size);
        double w = Math.Max(1.0, size.Width), h = Math.Max(1.0, size.Height);

        switch (control)
        {
            case MaskControlHandle.Move:
            {
                double tx = Math.Clamp(dx / w, -2.0 - original.X0, 3.0 - original.X0);
                double ty = Math.Clamp(dy / h, -2.0 - original.Y0, 3.0 - original.Y0);
                result.X0 += tx;
                result.Y0 += ty;
                if (original.Kind == MaskKind.Linear)
                {
                    result.X1 += tx;
                    result.Y1 += ty;
                }
                break;
            }
            case MaskControlHandle.LinearStart:
            case MaskControlHandle.LinearEnd:
            {
                double a = Angle(original, size) * Math.PI / 180.0;
                double projection = dx * Math.Cos(a) + dy * Math.Sin(a);
                double shiftX = projection * Math.Cos(a) / w;
                double shiftY = projection * Math.Sin(a) / h;
                if (control == MaskControlHandle.LinearStart) { result.X0 += shiftX; result.Y0 += shiftY; }
                else { result.X1 += shiftX; result.Y1 += shiftY; }
                if (Width(result, size) < 0.003) return PhosJson.DeepClone(original);
                break;
            }
            case MaskControlHandle.Rotate:
            {
                double initial = Math.Atan2(start.Y - c.Y, start.X - c.X);
                double current = Math.Atan2(end.Y - c.Y, end.X - c.X);
                double delta = original.Kind == MaskKind.Radial ? initial - current : current - initial;
                double degrees = Angle(original, size) + delta * 180.0 / Math.PI;
                if (constrained) degrees = Math.Round(degrees / 15.0) * 15.0;
                if (original.Kind == MaskKind.Linear)
                {
                    result = SettingLinear(original, null, degrees, size);
                }
                else
                {
                    result = Ellipse(original);
                    result.RadialAngle = degrees;
                }
                break;
            }
            case MaskControlHandle.RadialX:
            case MaskControlHandle.RadialY:
            case MaskControlHandle.Feather:
            {
                result = Ellipse(original);
                double a = -result.RadialAngle * Math.PI / 180.0;
                double ex = end.X - c.X, ey = end.Y - c.Y;
                double lx = ex * Math.Cos(a) + ey * Math.Sin(a);
                double ly = -ex * Math.Sin(a) + ey * Math.Cos(a);
                double baseDim = Math.Max(1.0, Math.Min(w, h));
                if (control == MaskControlHandle.RadialX)
                    result.RadiusX = Math.Clamp(Math.Abs(lx) / baseDim, 0.003, 4.0);
                if (control == MaskControlHandle.RadialY)
                    result.RadiusY = Math.Clamp(Math.Abs(ly) / baseDim, 0.003, 4.0);
                if (constrained && control != MaskControlHandle.Feather)
                {
                    double r = control == MaskControlHandle.RadialX
                        ? (result.RadiusX ?? result.Radius)
                        : (result.RadiusY ?? result.Radius);
                    result.RadiusX = r;
                    result.RadiusY = r;
                }
                if (control == MaskControlHandle.Feather)
                {
                    double rx = Math.Max((result.RadiusX ?? result.Radius) * baseDim, 1.0);
                    double ry = Math.Max((result.RadiusY ?? result.Radius) * baseDim, 1.0);
                    result.Feather = Math.Clamp(1.0 - double.Hypot(lx / rx, ly / ry), 0.0, 1.0);
                }
                break;
            }
        }
        return result;
    }
}

public sealed class MaskDragSession
{
    public MaskPoint Start { get; }
    public Mask BaseMask { get; }

    public MaskDragSession(MaskPoint start, Mask baseMask)
    {
        Start = start;
        BaseMask = PhosJson.DeepClone(baseMask);
    }

    public Mask Updated(MaskControlHandle control, MaskPoint end, MaskSize size, bool constrained = false) =>
        MaskGeometryMath.Dragging(BaseMask, control, Start, end, size, constrained);
}
