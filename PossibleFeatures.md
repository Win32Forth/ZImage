# Possible features from PhotoCraft and RattleCraft

Reviewed 2026-12-26 from the public source of two projects:

- [PhotoCraft](https://github.com/storytold/photocraft) (storytold/photocraft). MIT or Apache-2.0. Copyright (c) 2026 ArtCraft Team and the PhotoCraft contributors. A Rust editor aimed at Photoshop’s document model.
- [RattleCraft](https://github.com/codejunkie99/rattlecraft) (codejunkie99/rattlecraft). Apache-2.0. Its readme says PhotoCraft inspired the functions and the command names.

Nothing in this list is implemented here except the Auto tone and Auto Color changes described below. The Mac executables were not linked or run. Algorithms that were brought across were rewritten in Swift.

Both projects say they are early. PhotoCraft’s readme says it is early alpha and not a daily replacement for Photoshop. A large commit count is not a measure of finish. RattleCraft’s own parity page compared PhotoCraft’s public product page and says that page was written without running PhotoCraft or reading its source. RattleCraft also says its window tests run without a display, and that nobody used that version with a real pen or a real printer. Where a feature is marked partial in their own notes, this document says so.

## Auto tone, the one change made

ZImager’s Auto button measured luminance percentiles and drove Exposure, Contrast, Highlights, Shadows, Whites, and Blacks toward a fixed middle of sRGB 0.45. A night picture and a snow picture were both pulled toward that same middle, which is why Auto came out too dark or too bright.

PhotoCraft’s ordinary Levels Auto is the policy now used by the button. It lives in `crates/algo/src/tone/auto_levels.rs` as `brightness_contrast`. The Swift rewrite is `ZImager/Editor/ToneAuto.swift`. The bundled notice is in `ZImager/Acknowledgements.txt`.

The composite row is the same for red, green, and blue, so a color cast stays. Black and white move inward only when both ends of the pooled histogram have empty bins, by the smaller of those two gaps, and never by more than 25.5 levels (about a 1.25 contrast gain). An image that already reaches black or white keeps 0 and 255. Gamma then moves the luma-weighted mean halfway, in log terms, toward middle gray. Samples on the black and white inputs do not count, because gamma cannot move them. The result is written to the Spectrum handles. Exposure, Brightness, Contrast, Highlights, Shadows, Whites, and Blacks are cleared, because the sample is the picture before the current tone and a leftover slider would apply the correction twice. Texture, Details, Clarity, Dehaze, color, the curves, and the vignette stay.

PhotoCraft also has three other automatic rows. Auto Color is now the button in the Color panel. The other two are not wired up:

- Auto Tone stretches each channel on its own 0.1 percent clip. That removes a cast and can look harsh.
- Auto Contrast stretches the pooled histogram and leaves gamma at 1.
- Auto Color uses the per-channel clip and a gamma that pulls each channel’s median toward the average of the three medians. ZImager writes that row on its own, after Spectrum and before the curve. Temperature, Tint, and the brightness Auto stay.
- Find Dark and Light Colors neutralizes the darkest and lightest colors along one line, with a stretch factor capped at 4.

RattleCraft’s `auto_contrast_surface` and `auto_color_surface` in `rust-engine/src/rt_core/retouch/mod.rs` were read and left out. Contrast stretches every channel from the single darkest luma sample to the single brightest. Color does the same per channel from each channel’s own minimum and maximum. There is no 0.1 percent clip and no halfway gamma. A dark frame that does not already touch both ends is pulled to the full 0…255 range. That is the overshoot the button was already producing.

PhotoCraft’s Camera Raw `auto_tone` is a separate percentile fill for that filter. It is not the Levels Auto, and it is not what the ZImager Auto button runs.

## What ZImager already covers

ZImager is a photo browser and a single-picture editor.

- Disk folders and the Synology library, with dates, organize, move, folder merge, rename, word search, previews, and a main/mirror pair.
- One non-destructive grade: exposure through blacks, texture, clarity, details, dehaze, vibrance, saturation, temperature, tint, spectrum levels, point curves, vignette, and a skin grade.
- Geometry: crop, rotate, flip, horizon, keystone, and offsets.
- Repairs: spot, scratch, dust, red eye, and inpaint, stored as a list on that one picture.
- A two-photo join that writes a TIFF of the two frames side by side or one above the other.
- Video playback with a session grade, and export of that grade to a new movie.
- Export of one flat picture, including JPEG, HEIC, TIFF, PNG, WebP, JPEG XL, AVIF, OpenEXR, a flat PSD, and a 16-bit linear DNG.

The gaps below are the things those two editors do that this list does not.

## Photo management

PhotoCraft and RattleCraft are editors. They open a document. They do not keep a library of photographs, folders of originals, or a catalog.

The ArtCraft app that does is [LightCraft](https://github.com/storytold/lightcraft), a third project, MIT or Apache-2.0, not one of the two named here. Its readme describes a Lightroom-style library: All Photos, Recently Added, Picks, By Date, nested albums, Recently Deleted, star ratings, pick/reject flags, and color labels. Develop settings can be written to XMP sidecars. Export covers JPEG, PNG, TIFF, a flat PSD, WebP, AVIF, JPEG XL, DNG, and the original, with naming templates and a metadata policy. Its own feature table marks video, on-screen HDR display, and some library modules as missing or unfinished. It is the same early-alpha family as PhotoCraft.

ZImager’s library, server folders, dates, and word search already occupy this ground. LightCraft’s additions that ZImager does not have are albums independent of the folder tree, ratings and flags, color labels, XMP sidecars that round-trip develop settings, and a raw developer aimed at camera files rather than a rendered picture.

## HDR merging

PhotoCraft’s “HDR Toning” is one adjustment on one picture. It is a tone map, not a merge of bracketed frames.

RattleCraft’s readme and parity tables do not describe bracket merging.

LightCraft’s `docs/merge.md` describes Photo Merge: HDR, panorama, and HDR panorama. Frames are ordered by EXIF exposure or by median luminance. Alignment uses features and RANSAC. Deghost has off, low, medium, and high. The output is a 16-bit float linear DNG. Their parity notes say JPEG brackets are treated as linear, every frame is held as 32-bit float (a 67 megapixel frame is on the order of a gigabyte), and AI denoise does not run on the merged DNG. Those notes are theirs, and they mark the HDR merge row as partial for those reasons.

ZImager can export one picture as a linear DNG or as half-float OpenEXR, and it can join two pictures into one TIFF. It does not align a bracket, deghost it, or write a merged HDR.

## Layers, masks, and adjustment layers

PhotoCraft’s document is a stack. The readme lists groups, clipping masks, pixel masks, vector masks, fill layers (solid, gradient, pattern), adjustment layers, smart objects with smart filters, opacity and fill, 27 Photoshop blend modes plus six Paint.NET variants, locks, color labels, and merge, flatten, and rasterize.

The adjustment layers it names are Curves, Levels, Vibrance, Hue/Saturation, Black and White, Channel Mixer, Gradient Map, Photo Filter, Selective Color, Color Lookup, Shadows/Highlights, Replace Color, Match Color, HDR Toning, Desaturate, and Equalize. It says Light, Clarity, Dehaze, and Grain also exist and do not all apply as adjustment layers. The readme’s count is 19.

A mask can come from a marquee, a lasso, the Magic Wand, Quick Selection, Object Selection, or Select Subject, then be feathered, expanded, contracted, smoothed, or grown. Select Subject is described as on-device. RattleCraft’s parity note says its own subject selection is a classical algorithm without a trained model, so it does not know objects, and its object selection is a color model plus a graph cut.

Layer styles in both projects are drop shadow, inner shadow, outer glow, inner glow, bevel and emboss, satin, stroke, and color, gradient, and pattern overlay.

RattleCraft says it has 16 adjustment types and the same 10 style kinds. Its parity page marks smart objects and smart filters partial because some paths drop to 8 bits inside a 16-bit or 32-bit document.

ZImager stores one grade and one repair list on one picture. Spectrum and the curves affect the whole frame. There is no layer, no mask on an adjustment, no blend mode, and no style.

The smallest piece of that model that would fit ZImager’s editor, if it were built later, is one mask on the existing grade so Auto, Spectrum, or a curve could cover part of the picture. A full layer stack, with groups and styles, is the application PhotoCraft is, and it is not a control to add beside Tone.

## PSD and other layered files

PhotoCraft reads and writes layered PSD and PSB. Its readme says re-saving matches the render of 307 of 309 psd-tools files and 169 of 170 files in a mixed set, and that unknown blocks are carried instead of dropped. It also says a re-saved file is not byte-identical, because image resources, layer records, and the composite are rewritten. A separate `craft-psd` crate, used without the document model, is what they say reproduces parseable files byte for byte. Documents can be 8, 16, or 32 bits, in RGB, gray, CMYK, or Lab.

Other layered formats named on that page: layered TIFF, Paint.NET PDN (read), OpenRaster (read and write), GIMP XCF (read), Krita KRA (read), SVG as shape layers, Affinity documents (read only, with a warning for unsupported parts), and a native `.pcraft` file. Flat formats include PNG, JPEG, TIFF, WebP, GIF, BMP, TGA, ICO, QOI, PNM, OpenEXR, Radiance HDR, and FITS. HEIC is read-only in official builds. AVIF write is optional. JPEG XL decode is listed as unavailable.

RattleCraft’s readme says a Photoshop file keeps the bytes that did not change. Its parity page is more specific: type layers, smart objects, artboards, shapes, adjustments, and styles can change; vertical text, text on a path, slices, smart filters, and grid warps are kept but cannot be edited. The byte-for-byte check it cites is 77 of 77 files in its own set, and that set has no PSB, no CMYK, no Lab, and no adjustment layer.

ZImager opens a PSD through the system image reader, which yields the flattened picture, and it writes a flat PSD (8-bit sRGB or 16-bit Display P3, no layers, long edge over 30,000 refused). It already writes OpenEXR and a linear DNG. It does not round-trip layers, channels, type, or smart objects.

## Performance

PhotoCraft’s engine uses copy-on-write tiles of 256 by 256, a CPU compositor as the reference, and a wgpu compositor (Metal, Vulkan, DX12, WebGPU) for the canvas. Filters are described as multithreaded. Undo stores tile differences rather than a full frame.

RattleCraft’s parity note says the GPU moves, scales, and turns the picture as tiles, and that the compositor and the filters still calculate the picture on the CPU. Its benchmark page times a 3840 by 2160 document with 20 layers. The Photoshop column on that page was not measured; the note says the comparison script ran only with stand-ins.

ZImager renders through Core Image, keeps a downscaled preview, and limits spot repair to a patch around the brush. That already matches a single-picture editor. A tile store pays off when a document has many layers and the undo stack must keep them. It does not, by itself, make Auto or the library faster.

## The rest of PhotoCraft

These are in the PhotoCraft readme and are absent from ZImager. They are listed so the review is complete. Each one belongs to a layered document editor.

Tools named there: Move, Artboard, rectangular and elliptical marquee, single row and column marquee, selection brush, lasso, polygonal lasso, magnetic lasso, object selection, quick selection, magic wand, crop, perspective crop, slice, slice select, frame, eyedropper, color sampler, ruler, note, count, remove, spot healing, healing brush, patch, content-aware move, red eye, brush, pencil, mixer brush, color replacement, clone stamp, pattern stamp, history brush, art history brush, eraser, background eraser, magic eraser, gradient, paint bucket, outline fill, blur, sharpen, smudge, adjustment brush, dodge, burn, sponge, pen, freeform pen, curvature pen, anchor-point tools, horizontal and vertical type, type mask, path and direct selection, rectangle, ellipse, triangle, polygon, star, line, custom shape, hand, rotate view, and zoom. The readme says the Art History Brush is still partial, and that a menu item being wired to a command is not the same as the command matching Photoshop.

Brush engine: shape dynamics, scattering, texture, dual brush, color dynamics, transfer, pose, wet edges, build-up, and smoothing, driven by pen pressure, tilt, rotation, and direction. Presets and strokes that replay.

Type: point and paragraph text on the canvas, character and paragraph controls, type layers that stay editable and survive PSD. RattleCraft marks Indic, Khmer, Myanmar, Tibetan, and vertical text on a path as missing.

Vectors: shape layers, pen tools, boolean combine, the Paths panel, vector masks, dashed strokes. PhotoCraft says 116 of 116 shape layers in its PSD corpus match Photoshop’s pixels.

Filters with a live preview inside the selection: Gaussian, box, motion, radial, surface, smart, lens, and shape blur; the blur gallery (tilt-shift, iris, field, spin, path); sharpen; reduce noise; twirl, wave, ripple, displace, shear, zig zag; pixelate; stylize (oil paint, wind, extrude); render (clouds, fibers, lens flare, lighting effects). Smart filters stay editable on a smart object.

Color: RGB, gray, CMYK, and Lab at 8, 16, and 32 bits. ICC assign and convert, four rendering intents, black point compensation, soft proof, and gamut warning. RattleCraft marks its ICC path partial (one monitor profile, Windows needs a file) and says selections, plug-ins, and its neural models stay at 8 bits.

History: a history panel, toggle last state, and a history brush. ZImager has undo of its own edit log, and does not have a brush that paints back to an earlier state.

Automation: actions, a command palette, a registry of 500 or more commands, a CLI, a JSON control channel, batch apply, and an MCP server. RattleCraft counts 1,007 commands and 15 MCP tools, plus 7 more when a window is open.

Export As with format, quality, scale, and a file-size estimate. ZImager already exports the formats listed in the first section, without that dialog’s live size estimate.

## The rest of RattleCraft

Beyond the shared Photoshop-shaped surface, RattleCraft’s readme and parity page add:

- Camera Raw and Liquify as filters. PhotoCraft’s Camera Raw auto tone was read and not used for ZImager’s Auto button.
- A timeline: keyframes, video layers, GIF, APNG, WebP, AVI, and MP4. Their note says an MP4 from their own H.264 encoder has no sound, and WebM and ProRes need ffmpeg. ZImager already plays a video and exports a graded movie through AVFoundation.
- 3D layers: materials, lights, shadows, depth of field, texture painting, UV unwrap, saved cameras, GLB and OBJ. Their note says there is no path tracer, no camera keyframes, and no baked maps. Nobody has asked ZImager to be a 3D tool.
- Printing: page setup, tiles, picture package, separations, PDF, and IPP. Their note says text and shapes become pixels in the PDF, and Windows has no direct printing. ZImager writes a one-page PDF of the picture and does not drive a printer.
- A shader language for filters, 8-bit only, and plug-in packages. Their note says a plug-in that starts another program has no sandbox, and Photoshop plug-ins are not supported.
- Duotone, indexed color, bitmap, and multichannel modes, in addition to RGB, CMYK, Lab, and gray.
- Formal proofs of individual formulas (244 theorems in their count). The same page says the proofs are about formulas and do not prove the whole program.

## What would be worth building later

Ordered by how well it fits the editor ZImager is now. None of these are started. Auto Color, the first item from the earlier list, is now the button in the Color panel.

1. One mask on the existing grade, so Spectrum, the curve, or a repair can be limited to part of the frame. That is the part of their layer model that matches a single picture.
2. Bracket HDR and panorama, taken from LightCraft’s published method (align, deghost, linear DNG) if that work is requested on its own. It is a new pipeline, and their own notes list memory cost and JPEG brackets as open problems.
3. Ratings, flags, and albums on the library ZImager already has. Those are catalog fields, not a second editor.
4. Layered PSD round-trip, type, vectors, brushes, styles, and a GPU tile compositor. That is PhotoCraft’s product. Porting it would replace ZImager’s document model rather than improve the Auto button or the library.

RattleCraft’s min-and-max Auto Color should stay out. It is the behavior the Auto button was changed to leave behind.
