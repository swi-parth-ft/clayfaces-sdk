# Clayfaces

Clayfaces is a customizable 3D head-and-hands avatar kit for iOS and the web. It includes 95 appearance controls, 54 animated performances, and a working example for each platform.

[Download the developer kit](https://github.com/swi-parth-ft/clayfaces-sdk/releases/latest) · [Try the demo and guides](https://swi-parth-ft.github.io/clayfaces/) · [Buy me a coffee](https://buymeacoffee.com/parthant)

The [MIT license](LICENSE) covers the complete Clayfaces kit, including the source code, examples, character models, hands, customization assets, textures, sticker artwork, and animation data on both platforms. The bundled Three.js library carries its own [MIT copyright notice](Web/vendor/THREE-LICENSE.txt).

## Try it on iOS

Open `iOS/Example/ClayfacesExample.xcodeproj` in Xcode with an iOS 26 or newer SDK and Swift 6.2 or newer. Select the ClayfacesExample scheme and an iPhone simulator. Run it, tap **Edit character** to change the face, tap **Done**, choose a performance, then tap **Play performance**.

To embed it in your own app, add the local `iOS` folder using Xcode’s **Add Package Dependencies → Add Local**. Link the Clayfaces product to your app target. The package bundles the Metal shaders and resources.

```swift
import SwiftUI
import Clayfaces

struct CharacterCard: View {
    @State private var look = AvatarRecipe()
    @State private var action: ClayfacesPerformance?
    @State private var editing = false

    var body: some View {
        VStack {
            ClayfacesView(appearance: look, performance: action)
                .aspectRatio(1, contentMode: .fit)
            Button("Wave") { action = ClayfacesPerformance("person_waving") }
            Button("Customize") { editing = true }
        }
        .sheet(isPresented: $editing) { ClayfacesEditor(appearance: $look) }
    }
}
```

Use `ClayfacesPerformance.actions` to populate a picker. Assign a new performance to replay an action. Save the appearance returned by the editor with `try look.encoded()`. Read saved JSON with `AvatarRecipe.decode(data)`.

### Prepare an avatar before opening its screen

Once you have the saved recipe, pass it to the Swift package from an earlier screen, for example in a SwiftUI task.

```swift
.task(id: look) {
    try? await ClayfacesView.preload(appearance: look)
}
```

Preloading prepares the head and shared hand geometry and saves a neutral portrait on the device. Show `ClayfacesView(appearance: look)` as usual. The view uses the matching portrait until its first live frame arrives. Concurrent requests for the same look share the preparation. Individual gestures load their additional hand motion as needed.

Preloading is optional. The default look has a bundled portrait. A custom look that has never been rendered shows a neutral placeholder during its first load. Displaying the avatar or saving it in the editor creates its portrait automatically. Later launches can reuse the portrait while the 3D head loads. iOS may reclaim the local cache.

## Try it on the web

From the unzipped kit folder, run `python3 -m http.server 8000 --bind 127.0.0.1` and open [the local example](http://127.0.0.1:8000/Web/). This command serves the example files from your own computer. For an existing website, copy the sibling `Web` and `WebAssets` directories into your site's static files. Serve JavaScript as modules. Keep the filenames and relative paths when copying. The browser needs WebGL 2 and DecompressionStream.

```html
<div id="avatar" style="width: 320px; height: 320px"></div>
<button id="wave" type="button">Wave</button>
<script type="module">
  import { createClayfaces } from './Web/character.js';
  const character = await createClayfaces(document.querySelector('#avatar'));
  document.querySelector('#wave').onclick = () => character.play('person_waving');
</script>
```

The character can rotate when dragged. Double-click to face forward. Use `character.fields` and `character.palette` to build your own editor, or adapt the included one. Use `character.actions` for the performance picker. Call `character.dispose()` when removing the view. The player reads all its files from the same installation. It works with the internet disconnected when served locally.

## Sticker artwork

Both players include 26 original sticker textures across 17 performances. The editable vector files are in `Artwork/Stickers`. Their transparent canvases give each effect its position in the animation, including separate front and back layers for the orbiting birds.

To edit a sticker, keep its canvas size and draw inside the existing sprite area. With Python 3.12 and the authoring packages `resvg-py==0.5.0` and `Pillow==13.0.0` installed, run `python3 Conversion/build-stickers.py` from the kit folder. It rebuilds the bundled iOS artwork and both web asset indexes. Apps and websites already have everything they need for playback.

## Share one look between iOS and web

Both players accept the same JSON. For example, this sets the first non-default freckle option on the default yellow complexion.

```json
{"skin":12,"shade":0,"values":{"Skin details/Freckles":3}}
```

On the web, pass the recipe to `await character.setAppearance(recipe)`. Read it with `character.getAppearance()`. The web example’s **Save look** and **Open look** buttons write and read this JSON. **Catalog/** lists the 95 head appearance fields in 11 categories, the 17 skin tones and the 54 performance IDs. The facial rig has 52 expression channels. Pass weights from 0 to 1 to `character.setExpression(weights)`; passing `null` returns to idle.

## Updates

A release is a versioned ZIP. To update an iOS app, replace the local Swift package and rebuild. To update a website, deploy the matching `Web` and `WebAssets` folders together. Existing installations keep their bundled version until the developer updates them.

To verify the kit and build the versioned ZIP and SHA-256 checksum, run `python3 Tools/package.py` from the repository root with Python 3.11 or later. Output goes to `Releases/`. Pass an output directory as the first argument to write it elsewhere.
