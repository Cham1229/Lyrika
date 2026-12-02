"""Generate Lyrika's bounded timer mask font using fontTools."""

from io import BytesIO
from pathlib import Path

from fontTools.feaLib.builder import addOpenTypeFeaturesFromString
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.t2CharStringPen import T2CharStringPen


def make_font():
    digits = [f"digit{digit}" for digit in range(10)]
    glyphs = [".notdef", "space", *digits, "colon", "ligatureempty", "ligaturefull"]
    builder = FontBuilder(500, isTTF=False)
    builder.setupGlyphOrder(glyphs)
    builder.setupCharacterMap({
        ord(" "): "space",
        0xA0: "space",
        ord(":"): "colon",
        **{ord(str(digit)): name for digit, name in enumerate(digits)},
    })

    char_strings = {}
    metrics = {}
    for glyph in glyphs:
        filled = glyph == "ligaturefull"
        width = 500 if glyph in {"ligaturefull", "ligatureempty"} else 0
        pen = T2CharStringPen(width, None)
        if filled:
            pen.moveTo((0, 0))
            pen.lineTo((0, 500))
            pen.lineTo((500, 500))
            pen.lineTo((500, 0))
            pen.closePath()
        metrics[glyph] = (width, 0)
        char_strings[glyph] = pen.getCharString()

    builder.setupCFF(
        "Custom-Regular",
        {"FullName": "Custom Regular", "FamilyName": "Custom", "Weight": "Regular"},
        char_strings,
        {},
    )
    builder.setupHorizontalMetrics(metrics)
    builder.setupHorizontalHeader(ascent=500, descent=0, lineGap=100)
    builder.setupNameTable({
        "familyName": "Custom",
        "styleName": "Regular",
        "fullName": "Custom Regular",
        "psName": "Custom-Regular",
        "uniqueFontIdentifier": "Lyrika.Custom-Regular.1",
    })
    builder.setupOS2(sTypoAscender=500, sTypoDescender=0, sTypoLineGap=100, usWinAscent=500, usWinDescent=0)
    builder.setupPost()
    substitutions = []
    for second in range(60):
        first, last = divmod(second, 10)
        replacement = "ligaturefull" if second < 30 else "ligatureempty"
        substitutions.append(f"sub {digits[first]} {digits[last]} by {replacement};")
    addOpenTypeFeaturesFromString(builder.font, "feature liga {\n" + "\n".join(substitutions) + "\n} liga;")

    builder.font.recalcTimestamp = False
    builder.font["head"].created = builder.font["head"].modified = 3_786_825_600
    output = BytesIO()
    builder.save(output)
    return output.getvalue()


if __name__ == "__main__":
    root = Path(__file__).resolve().parent.parent
    resource = make_font()
    for target in ("LyrikaApp", "LyrikaWidgetExtension"):
        (root / "Targets" / target / "Resources" / "Custom-Regular.otf").write_bytes(resource)
