# Views

Every view in one index with the topic that documents it, then text, images, shapes, SVG drawings and hosted content. Read the index to find a view.

[Index](#index) · [Text and images](#text-and-images) · [Shapes and drawings](#shapes-and-drawings) · [Hosted content](#hosted-content) · [SVG support](#svg-support)

## Index

Each view takes modifiers (`.padding(12)`, `.background(.card)`) or the same properties as labelled arguments. A view takes one value without a label; `loomc check` reports a second one, which would replace the first. A modifier also takes its value under the name its entry shows (`.blur(radius: 8)` is `.blur(8)`). `loomc docs <View>` prints one entry.

| View | Topic | What it is |
|---|---|---|
| `VStack`, `HStack`, `ZStack` | `layout` | Vertical, horizontal and overlapping stacks |
| `Grid`, `Wrap`, `Group`, `ViewThatFits`, `Spacer`, `Divider` | `layout` | Eager grid, wrapping rows, grouping, the first child that fits, flexible space, a separator line |
| `ScrollView`, `Pager` | `lists` | Scroll container with offset and anchors; swipeable pages |
| `List`, `LazyGrid` | `lists` | Lazy keyed rows and cells |
| `Text`, `Span` | `views`, `text` | Text with interpolation; a styled run inside a `Text` |
| `Image` | `views` | Theme image, SF Symbol or host image key |
| `Rect`, `Circle`, `Path`, `Svg`, `MetalView` | `views` | Shapes, SVG path data, SVG drawings, a Metal fill |
| `Media`, `Particles` | `views` | Content the host draws; a particle emitter |
| `Button`, `Toggle`, `Slider`, `StepSlider`, `Segments`, `Progress`, `Spinner` | `controls` | Buttons, switches and values |
| `TextField`, `SearchField`, `TokenField`, `CodeField`, `KeyEntry`, `TimePicker`, `ColorPicker` | `controls` | Native text input, a document-drawn entry and pickers |
| `RadialProgress`, `InfiniteProgress`, `VoiceBlob`, `GlassWave`, `FireTimer`, `PieChart`, `Chart`, `ChartPreview`, `ChartLegend` | `specialised` | Product views: progress rings, audio, stories, charts |
| `Physics` | `physics` | 2D rigid and deformable bodies |
| `Scene3D`, `Mesh`, `Light`, `Voxels`, `Terrain`, `Model`, `Panel3D` | `scene3d` | 3D scenes |

## Text and images

### Text

`Text("string \(expr)")`

    Text("Hello, \(name)").font(.headline).color(.secondary).lineLimit(2)

Text with interpolation. Font, colour and line height inherit from containers; fonts, truncation, markdown, spans and counters are in the `text` topic. A `Text` box is as wide as its text and wraps when offered less.

### Span

`Text { Span("a"); Span("b").bold() }`

A styled run inside one `Text` paragraph; not a view of its own (the `text` topic, Spans).

### Image

`Image("name")`

    Image("chevron.right").color(.secondary).frame(width: 12, height: 12)

A theme image, else an SF Symbol tinted with the foreground colour; without a frame it takes the image's own size, and `Image("")` shows nothing. A name the host's image source owns (an avatar, a photo) loads asynchronously; give it a `frame`.
- `Image("icon.chatHeaderTranslate").tint(.accent)` fills the image's alpha with the current accent colour. Apply `tint` directly to the `Image`. It tracks theme changes. Theme bitmaps keep their original colours by default. `color` affects only SF Symbols.
- A picture with one grey channel (black or white artwork an asset catalog stores that way) ignores `tint`. `tint(.accent, grey: true)` (the property `greyTint`) tints it too, like the same picture in RGB.
- `hoverTint` and `pressTint` override the tint when you hover over or press the enclosing button. Host-loaded photos and stickers ignore these tints.
- `Path(data).contentMode("original")` preserves path coordinates in local points, including for keyframes. Use it for freehand strokes and paths that share a coordinate system. The default mode fits each path to its frame.
- `contentMode("fit" / "fill" / "center" / "stretch")` places theme images and host photos in their frames. `fill` and `center` clip to the frame. Changing the mode of a photo delivered as an original bitmap updates its placement in the same frame without loading it again. `contentMode("slice T L B R")` stretches a theme image as a nine-slice.
- `crossfade()` (or `crossfade(seconds)`) cross-fades a changed name.
  An image the host's image source delivers (an avatar, a photo) fades only with `hosted: true`: `Image(on ? "call:mute:active" : "call:mute:normal").crossfade(0.2, hosted: true)`.
  The old image stays until the source delivers the new one, which then fades over it, whatever the source answers for `animated`. The first image, the same name at a new size and an unchanged content identity do not fade.
- `holdsFirst()` (or `holdsFirst(revealing)`) keeps the first picture the host's image source delivers for a name, also under a `layerEffect`.
  A later picture for the same name waits and shows, without a fade, in the frame the modifier turns off; a new name starts over.
- `renderingMode("original")` draws an asset named by its file (one the theme doesn't have) in its own colours; the default, `"template"`, fills its shape with the foreground colour. Theme images and SF Symbols don't change.
- `grayscale(linear: true)` turns the picture grey once, when it is drawn, with the luminance taken in linear light (the look of a Device Gray bitmap). `linear: false` shows the colours; a `tint` wins over both. The shader `.colorEffect("grayscale", amount)` weighs the encoded colours and can animate.
- `symbol(size: 18, weight: .semibold)` draws an SF Symbol with `NSImage.SymbolConfiguration(pointSize: 18, weight: .semibold)` at its natural size, centred, shrinking it only when it doesn't fit the frame, then fills it with the foreground colour.
  With an explicit `contentMode` it is drawn once into a bitmap of its natural size in whole pixels, and the mode places that bitmap in the frame the way a layer's contents gravity does: `contentMode("fit")` scales it up or down to fit, filtered like any layer contents.
  Without a `frame` the view is as large as that symbol. Without `size:` the point size is 0.8 of the frame's shorter side and the glyph is scaled to fit. `weight` defaults to the font weight.
- `symbol(fallback: "icon.optionLock")` draws that theme or asset image instead where the symbol can't be drawn (always below macOS 11, or an unknown name), filled with the symbol's colour; an own `tint` still wins. Rows that flatten their images draw the same bitmap.
- `symbol(...)` without a `fallback:` draws nothing where the symbol is unavailable, and the view keeps its size; a plain `Image` of an unknown name draws its placeholder dot. `symbolAvailable(name)` (the `stdlib` topic) tells which case it is.
- `sampling("nearest" / "linear" / "trilinear")` picks how Core Animation filters the bitmap when it is drawn larger or smaller than its pixels; the default is `linear`, as on a plain `CALayer`. `trilinear` adds mipmaps when shrinking. On `Media` it applies to the host's layer.
- `checkmark("selectedName").selected(on)` overlays a selection checkmark that pops in and out.

#### Picture size

Host-loaded pictures (avatars, photos, thumbnails, remote URLs) arrive asynchronously. Without a size or a placeholder the view starts at zero and flashes or shifts surrounding views when the bitmap arrives. `loomc check` warns when a host-loaded `Image` lacks width, height, or both:

Wrong, the picture starts at zero height and pushes rows down when it loads:

    VStack {
        Image("photo:42")
        Image(row.photo).fillWidth()
    }

Right, reserve both axes directly, with an aspect ratio, or with a sized `ZStack` placeholder:

    VStack {
        Image("photo:42").frame(width: 120, height: 90)
        Image(row.photo).fillWidth().aspect(16 / 9)
        ZStack { Rect().fill(.surface).frame(width: 120, height: 90); Image(row.photo) }
    }

Icons and SF Symbols (`.symbol`, `.color`, `.tint`, `.checkmark`, `"theme:…"`, `"icon.…"`), hidden views, and `.holdsFirst()` stay quiet.

## Shapes and drawings

### Rect, Circle

`Rect()`, `Circle()`

Also written `Rectangle`.

Shapes. `.fill`/`.background` colours them, `.cornerRadius` rounds a `Rect`, `.border` strokes them. A full-size `Rect().fill(.overlay)` is a scrim; two `Rect`s in a `ZStack(alignment: .leading)` are a progress bar.

### Path

`Path("M0 0 L10 0 L5 8 Z")`

SVG path data (`M L H V C S Q T A Z`, absolute or relative) scaled to fit its frame, keeping its aspect ratio; filled with `.fill`/`.foreground`, stroked with `.border(color, width)`, partly drawn with `stroke(start:end:)`.
The data is parsed as SVG parses it: repeated parameters, compact numbers such as `.5.5` and `1e1-2`, compact arc flags, smooth `S`/`T` reflecting the previous control point, elliptical arcs, and a command after `Z` starting a new subpath at the closed one's start.
Give it a `.frame`. Each path is fitted by its own bounding box, so paths that must line up (a chart line and its area) need the same box: start both with `M0 0 L0 0` and end with `M<w> <h>`.

### Svg

`Svg("icon.svg")`, `Svg("""<svg viewBox="0 0 24 24">…</svg>""")`

A vector drawing compiled from SVG when the document compiles: inline text starting with `<`, or a file next to the `.loom` source (relative, no `..`). Its size is the SVG's `width`/`height`, else its `viewBox`; a frame with only a width or a height keeps the aspect ratio. `.color(.token)` is SVG `currentColor`, so icons follow the theme; `tint(.token)` recolours the whole drawing.
The compiler appends shapes and clip paths to the drawing’s shared coordinate and command buffers. Paths, basic shapes, groups, `use`, transforms, gradients, patterns, clip paths and simple masks are drawn; scripts, external references, `text`, filters and animations are ignored with a warning. The full list and the limits are under [SVG support](#svg-support).

### MetalView

`MetalView("aurora", "accent", "pink", animated: true)`

A rectangle whose pixels a Metal fill function generates (arguments as in `.shader`). Built-ins: `aurora(colorA, colorB, colorC, speed)`, `gradient(colorA, colorB, angle)`. Give it a `.frame`.

## Hosted content

### Media

`Media("kind:id").frame(width: 120, height: 120)`

Content the host draws: the host's media factory turns the name into a native view (an animation, a sticker, a video); the name's format is the host's. Without a host, or for a name the host doesn't know, the box stays empty and shots draw nothing.
The name can follow state (`Media(playing ? "\(id):play" : "\(id):still")`), and the view updates in place. The size comes from `.frame`. A hosted view is native: it paints above Loom's layers, like a text field (the `overlays` topic, rule 5). How hosted views follow animations and clipping: the `hosting` topic.
Bytes the host supplies at run time (Lottie JSON it downloaded) use `Media("lottie:data:<id>")` with playback flags (`loop`, `paused`, `from=N`, `to=N`, `play=<token>`) and an `onChange` end event: the `hosting` topic, runtime media data.

### Particles

`Particles("fire.sks")`, `Particles(birthRate: 30, …)`

A particle emitter filling its frame; the arguments are those of `particles(…)` (the `surface` topic). Give it a `.frame`.

## SVG support

`Svg(…)` takes literal SVG (`<…>`) or a relative path without `..`, resolved beside the `.loom` file by `loomc` or by the host (default: main bundle).
Each drawing is validated and compiled once per `.loomb`. A one-axis `frame`, even in percent, keeps its aspect ratio.

- **Drawn:** `path` (the whole grammar;
  arcs become cubics), `rect` (with `rx`/`ry`), `circle`, `ellipse`, `line`, `polyline`, `polygon`, `g`, nested `svg` and `symbol` through `use`, `use`/`defs` (local `#id` references), `transform` (`matrix`, `translate`, `scale`, `rotate`, `skewX`, `skewY`), `transform-origin`, `viewBox`, `preserveAspectRatio`, `fill`, `stroke`, `stroke-width`, `stroke-linecap`, `stroke-linejoin`,
  `stroke-miterlimit`, `stroke-dasharray`, `stroke-dashoffset`, `pathLength`, `paint-order`, `fill-rule`, `clip-rule`, `opacity`, `fill-opacity`, `stroke-opacity`, `color`/`currentColor`, `display`, `visibility`, `linearGradient` and `radialGradient` (`gradientUnits`, `gradientTransform`, `spreadMethod`, focal points, stops with `stop-opacity`, `href` inheritance, `color-interpolation`,
  `transform-origin`),
  `clipPath` (both units, also clipped itself) and the same properties inside `style="…"` and `<style>` sheets. Colours: hex, `rgb()`/`rgba()`, `hsl()`/`hsla()` and the CSS names. Lengths take `px`, `pt`, `pc`, `Q`, `mm`, `cm`, `in`, `em`, `ex`, `rem` and `%`.
- **Markers.** Set `marker-start`, `marker-mid`, `marker-end` or `marker` to `url(#id)`. `orient` accepts angles, `auto` and `auto-start-reverse`. `context-fill` and `context-stroke` take the solid paints of the marked shape, and inside `use` those of the `use`. Gradient context paints and markers under `objectBoundingBox` clips are skipped with a warning.
- **Patterns** fill a shape with copies of their content, clipped to the shape: units, `viewBox`, `patternTransform` and `href` as in SVG. A pattern on a stroke, under an `objectBoundingBox` clip, or with more tiles than the element limit has room for is skipped with a warning, and the fallback color is drawn.
  A tile counts as one element and one more for each shape in it, so a pattern of one shape can have about 12,000 tiles in an app document, 500 in an untrusted one and 60 in a skin icon. A patterned shape and a mask take one clip path each. If a drawing only passes a limit because of its patterns and masks, all of them are skipped with a warning.
- **Masks** are drawn if they are made of filled shapes with one even brightness, which become a clip and an opacity, with black shapes on top that cut holes (at most 12, untrusted 6, in a skin icon 3), or of one shape with a gradient over one shape with a solid color, which gets the faded gradient. Other masks, and masks with a part that is ignored itself, are skipped with a warning.
- **Ignored with a compile warning:** `script` (never run), `on…` event attributes, external references (`href`/`url()` outside the document), `foreignObject`, `image`, `filter`, `text`, CSS variables, SMIL animations, `mix-blend-mode`, `background-color`, `clip-path` shapes such as `circle()`, `clip-path` on one of several clip shapes.
  XML entities, character references and the entities that the document declares are expanded; what they add counts towards the limit of the SVG's size. External entities are never loaded.
- **`<style>` selectors:** type, `*`, `.class`, `#id`, `[name]`, `[name=value]` and `:root`, joined by a space or `>`. Others, `transform` and `@media` conditions warn.
- **`switch`:** draws the first supported child with no `requiredExtensions` whose `systemLanguage` names English. Elsewhere an element with a `systemLanguage` that doesn't is left out.
- **Size.** Without a `viewBox` a missing width is 300 and a missing height 150, as in browsers. A drawing that reaches outside warns.
- **Limits.** App and user documents: 50,000 elements, 1,000,000 path points, 256 stops per gradient, nesting 48, `use` depth 8, 8 MB of SVG. Untrusted: 2,000 elements, 40,000 points, 32 stops, nesting 24, `use` depth 4, 256 KB. Expanded `use` copies count as elements. Decoding a `.loomb` checks these limits and every index, range and number again.
- **Rendering.** Layer mode uses one CAShapeLayer per fill or stroke and a masked CAGradientLayer per gradient. Views share a bounded Core Graphics bitmap cache keyed by size, scale, `currentColor` and tint. Memory pressure purges it.
  Flattened rows draw `Svg` into their bitmap. `tint(.token)` recolours the whole drawing.
