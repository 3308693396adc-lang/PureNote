# Recording visual system and language preferences

The existing Material 3 theme remains the base for Android and Windows. Blue
is the primary accent and violet marks AI functions. Reading surfaces remain
opaque; glass is reserved for bounded controls such as the navigation bar,
floating action button, editor toolbar, PDF toolbar, AI composer and action
sheets. List rows and document pages do not each add a backdrop filter.

`GlassStyle` carries the selected effect mode through the theme. `GlassSurface`
uses a clipped 12-sigma blur for Full Glass, a 5-sigma blur for Light Glass,
and an opaque surface for Reduced Effects. Reduced motion disables the blur.
On Android, `ActivityManager.isLowRamDevice` chooses Reduced Effects at runtime;
the user's selected preference is retained and the settings page explains the
effective reduction. This is an explicit fallback, not a measurement of GPU
speed on every device.

`AppSettings` adds optional `language` (`system`, `zh`, `en`) and `glassEffects`
(`full`, `light`, `reduced`) fields. Missing fields default to system language
and Light Glass. The existing unknown-field round trip is retained. Flutter's
Material localization delegates handle platform controls. Application-owned
labels use the centralized bilingual `ui_translations.dart` resources and
`UiText` / `uiLabel`; dynamic user names, document bodies, PDF text and chat
messages remain ordinary text. The editor's placeholder follows the locale
without modifying the document. Dates and weekday labels follow the locale.

Only known application labels are marked as localizable in action sheets;
unmarked dynamic action titles remain unchanged. Existing storage identifiers,
project scopes, chat messages and model prompts are not translated or migrated.

The AI renderer uses [flutter_markdown_plus 1.0.12](https://pub.dev/packages/flutter_markdown_plus)
(BSD-3-Clause, Android and Windows) for selectable Markdown prose. The existing
bounded, horizontally scrolling table renderer remains in place. External
images are not loaded automatically; HTTP(S) links open only on an explicit
tap. Existing messages are stored unchanged.

PDF reading keeps the existing continuous viewer, page state, outline and
annotations. Fit Width and Fit Page are explicit viewer actions; a page's
aspect ratio is not stretched. The viewer continues to bound rendered images
and retains the existing restore-after-page-geometry strategy.

Profile-only Dart defines can direct a test run to an isolated settings folder
and vault, disable access to real credentials, and collect bounded frame timings.
These switches are ignored by release builds and are not normal app settings.
Native device results and release gates must be reported separately from
simulator, profile and widget-test observations.
