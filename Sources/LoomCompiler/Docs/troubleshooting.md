# Troubleshooting

Messages from `loomc` and surprises at run time, each with its cause and fix. Read it when a check, a test or a shot does something you don't understand.

[Compiler messages](#compiler-messages) · [Test messages](#test-messages) · [Silent surprises](#silent-surprises)

## Compiler messages

| Message | Cause | Fix |
|---|---|---|
| `expected a $binding` | `$` on a field, a list item, a local or a loop variable, or a value where a control wants `$slot` | Bind a whole slot, or use the plain-value form: `Toggle(value: item.on).onTap { setOn(item.id, !item.on) }` (the `state` topic) |
| `expected '='` | An assignment target that is not one: `x[i].f += 1`, `x[i].f.toggle()`, `x[i].f.append(e)`, `x[i].f[j].g = e` | Write the whole value: `x[i].f = x[i].f + 1`, `x[i].f = x[i].f + [e]` (the `state` topic, Assignment targets) |
| `unknown mutation .f` | `x.f.toggle()` or `x.f.append(e)` | `x.f = !x.f`, `x.f = x.f + [e]` |
| `expected '}': this { is never closed` | A `}` is missing; the indentation decides which block it belongs to | Close the reported block |
| `state belongs at the top level of the document` (also `func`, `component`, `on`, `type`, `enum`, `meta`) | A declaration inside a view, a component or an action | Move it out; a component gets its state through a parameter |
| `x is an action function; call it inside an action` | A `func` body holds an `if`, an assignment or an action call, and a view calls it | Keep pure functions to `let`s and `return`, with `c ? a : b` for conditions |
| `unknown function Double` (or `Int`, `String`) | Numbers need no casts | `/` is real division; use `floor`, `round`, `str`, `parseInt` |
| `state x needs a constant initial value` | A top-level `let` or `state` reads state or calls a non-constant function | Move the `let` inside the root view to make it a local |
| `state x: computing its value when compiling takes more than 100000 evaluation steps` | A large `state` initialiser | Supply the data from the host or from `"state"` in the mock file |
| `This for loop builds every row at once and its collection has no compile-time bound` | A `for` over a state list, or over a top-level `let` (which is a slot), outside `List` | `slice(items, 0, 50)`, a `List` in a `ScrollView`, or the literal list inline |
| A loop warning about records without an id | Rows that move or animate need a stable key | `for item in list key item.id` |
| `… in every row of a List` | Glass, a backdrop, `blur`, `shadow(path: false)` or an animated shader is drawn again for each visible row | The replacement in the message (the `lists` topic, Effects in rows) |
| `This list row changes height … when its appearance request returns` | The row is shorter or taller while it loads, so the rows around it move | One height for both states ([Rows that wait for a request](#rows-that-wait-for-a-request)) |
| `a picture without a size/width/height or a placeholder` | A host-loaded `Image` has no reserved size on one or both axes and no sized `ZStack` placeholder | Give it `.frame(width: …, height: …)`, `.fillWidth().aspect(…)`, or a sized `ZStack` placeholder (the `views` topic, Picture size) |
| `Button takes ("title") { actions } or { label views }.onTap { actions }, not two blocks` | The SwiftUI form `Button { action } { label }` | Use one of the two forms |
| `send(…) is emit(…), which needs an event name …` | A function of your own is named `send` | Rename it (`sendDraft`) |
| `unknown action modifier .onScrollGeometryChange: …` (also `.task`, `.onSubmit`) | SwiftUI events that do not reach a document | The `start` topic, What a document cannot see or do |
| `unknown name rootX` in `.onTap` | Only `.onMenu` gets the pointer position | Anchor a drop-down at its control (the `overlays` topic) |
| `unknown view Picker` (also `Menu`, `Sheet`) | Loom has no such views | `Segments`, or an overlay (the `overlays` topic) |
| `unknown library ui` | `ui` is a host library | Build the overlay in the document, or pass `--profile` / `--library` |
| `unknown mocked library function` | The mock file scripts a library `loomc` doesn't declare | Pass the host's `--profile <dir>` or a `--library <manifest.json>` |
| An unknown colour token, font style or malformed hex colour | A strict lint: an error in `loomc check` | Use a name from the `theme` topic; the message lists the nearest ones |
| A warning about `contentTransition("textMorph")` on a view that is not a `Text` | On a title-form `Button` the modifier lands on the button | Put it on the `Text` inside a label-form `Button` |
| `.keyframes doesn't know the curve "easeInEaseOut"` (also a weight or a text alignment) | A misspelled or foreign name, which silently plays or shows the default | Use the name in the message; values that come from a variable or a parameter aren't checked |
| `regexMatches can't read this pattern and always returns nil` | The pattern uses syntax that Loom doesn't have | The message names the reason and the character; the `stdlib` topic lists what a pattern may contain |
| A warning about `.frame(...)` followed by `.padding(...)` | Padding on a fixed axis is inside the frame | Use `margin` for space outside |
| `skipped: <screen> does not compile` | The test or mock file's screen has an error | Fix the error reported under the screen |

## Rows that wait for a request

`loomc check` and the editor warn when a row of a vertical `List` starts at one fixed height and gets another one when a request from its `onAppear` returns. The rows around it move at that moment, which is easy to see while scrolling. `.rowHeight(…)` doesn't help: it is only a guess until the row is measured. Give both states the same height and show the loading content inside it.

This row changes from 24 to 64 points:

<!-- fragment -->
```loom
import time
state rows = [1, 2]
state details = [:]
ScrollView {
    List {
        for row in rows key row {
            if details[row] == nil {
                Rect().frame(height: 24).onAppear { details[row] = await time.sleep(250) }
            } else {
                Text("Ready").frame(height: 64)
            }
        }
    }
}.frame(height: 200)
```

This one keeps its place:

```loom
import time
state rows = [1, 2]
state details = [:]
ScrollView {
    List {
        for row in rows key row {
            ZStack {
                if details[row] == nil {
                    Rect().frame(height: 24).onAppear { details[row] = await time.sleep(250) }
                } else {
                    Text("Ready").frame(height: 64)
                }
            }.frame(height: 64)
        }
    }
}.frame(height: 200)
```

The check reports only what it can prove: both heights are fixed numbers, and the request fills the value that was missing. An ordinary compile doesn't run it. A host that checks the text of an editor passes `performanceChecks: true`.

## Test messages

| Message | Cause | Fix |
|---|---|---|
| `cannot tap #id: …` (also `type`, `focus`, `swipe`) | The message names the reason: no such id, hidden, outside the viewport, clipped, not tappable, not a bound field | Fix what it names; make the mock's `height` larger or `scroll` first |
| `cannot tap #id: it does not respond to taps` on a `Toggle(value:)` | It has `.onChange` but no `.onTap` | `Toggle(value:)` runs `.onTap` only |
| `cannot tap #tabs: it is a Segments control …` | A tap does not say which segment | `select("tabs", 1)` |
| `expectation failed: a == b: a is 3, expected 4` | The part of the expression that was false, with the values compared | Compare the values; `loomc tree` shows every element's frame and text |
| `no element has id x, so element("x").frame has no value` | The element does not exist when the test reads it | Check `exists` first, or `scroll(…)` a lazy row into range |
| `unknown function q in a test: the document has no func q` | A name that is neither a built-in nor a `func` of the document, or a lambda function such as `map` | Built-ins without lambdas, `state(…)`, `element(…)`, the document's pure functions, `where(list, "field", value)` (the `testing` topic) |
| `q is an on handler`, `q is an action function`, `q is an async func` in `expect` | A test expression calls only pure functions | `handle("q", args: […])`, then `expect` the state it sets; or move the value into a pure `func` and call that |
| `0:0: unsupported fixture expression` | A lambda in `expect` | `count(where(list, "field", value))` or an index |
| A test rejects `let`, `if` or `for` | A test body takes only commands | Inline the expression into `expect(…)` |
| `unknown handler reveal` | A `.reveal` block is not an `on` handler | `swipe("row-id", "option-id")` |
| `unknown test command move` (also `drag`) | Tests cannot drag | Emit from `.onMove` to an `on move(from, to)` handler and `handle("move", args: [0, 2])` |
| `expectEvent` counts 0 for an `emit` | The document has an `on` handler with that name, which takes the event | Test the handler's result, or rename the event |
| `each scenario action is one command, such as {"tap": "id"}` | Two keys in one action, such as `{"handle": "move", "args": [2, 5]}` | `{"handle": {"name": "move", "args": [2, 5]}}` |
| `unknown docs topic` | `loomc docs` takes a topic, a name or `search <text>` | `loomc docs` lists the topics |

## Silent surprises

| What you see | Cause | Fix |
|---|---|---|
| A dialog in a shot or in the app sits under a text field | Native views paint above Loom's layers | `.aboveNatives()` on the overlay |
| A short screen floats in the middle of the shot | A root view shorter than the viewport is centred | End the root `VStack` with `Spacer()` |
| A view or a row appears at once despite `.transition(.fade)` | The change was not animated | Wrap the change in `withAnimation`, or give the view `.animation(…)` |
| Rows insert at once although `meta structuralAnimation` is set | The engine does not read it; only the app's screen host and LoomDesktop do | `withAnimation` and a row `.transition` |
| `Toggle(value:)` does not run `.onChange` | The plain-value toggle runs `.onTap` | Use `.onTap { … }` |
| `Segments` titles are cut ("Chanr") | The default width is 68 pt per title plus 6 | `.fillWidth()` or a frame |
| A count badge drawn with `cornerRadius(…, curve: "drawn")` on a `Text` has no fill | The drawn fill is not drawn on a `Text` leaf | Put the background and the corner on an `HStack` around the text |
| A highlight `background` inside a word opens a gap | A span background is padded 4 pt on each side | Use `color` or `weight` for part of a word |
| `contains(text, "")` is false | An empty part never matches | Test `q == "" || contains(text, q)` |
| A drop-down is cut off at an edge | An ancestor clips or scrolls | Move it out of the clipping container, or use a menu at the pointer |
| `scrollOffset` after `scroll(3000)` is not 3000 | Rows not yet measured are estimated | Read the offset or check the row (the `testing` topic) |
| An `on` handler runs several times | It emits its own name | Call a `func` instead; emit a different name to reach the host |
| A colour or font has no effect with a host profile | The host profile allows tokens the host adds at run time, so names are not checked | Use a name from `loomc docs reference` |
| `loomc docs reference` lists different names in another folder | Inside a host repository `loomc` loads that host's profile | Run it where the document will be checked |
