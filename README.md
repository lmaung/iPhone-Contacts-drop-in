# Contact Drop-ins

A native macOS app for creating iPhone Contacts drop-in artwork from one dropped image and a contact name for file naming.

The first version creates:

- `1320 x 2868` poster PNG
- `1320 x 1320` avatar PNG

The poster does not include visible text. The app uses on-device face and person detection to keep crops centered around the person when possible. A black-and-white option is included for the monochrome iOS contact style.

Drag the poster or avatar preview to move the crop. Scroll over a preview to zoom in or out. The fine-tune sliders remain available for smaller positioning adjustments.

Generated files are saved into a `Contact Artwork` folder inside the output folder you choose, so using an iCloud Drive folder works well.

## Run during development

```sh
swift run
```

## Build a Mac app bundle

```sh
./Scripts/package-app.sh
```

The app bundle will be created at:

```text
build/Contact Drop-ins.app
```

## Planned growth

The renderer is kept separate from the AppKit interface so future AI features, such as subject selection, upscaling, or removing extra people from an image, can be added without rewriting the app.
