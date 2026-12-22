# Android PDF, knowledge base and chat maintenance notes

Updated: 2026-11-07. Resolved PDF packages for this change: pdfrx 2.11.0 and pdfrx_engine 0.9.0.

## File and memory boundaries

The production knowledge-base extractor opens a local PDF file. SAF stages it through the existing native streaming file-copy operation. SHA-256 is computed from a file stream. Do not route a large PDF through `VaultFs.readBytes`, a platform-channel byte array, or `PdfDocument.openData`.

OCR processes one PDF document and one page raster at a time. PNG encoding runs in an isolate, and OCR images use the scan service's owned-cache writer and cleanup. Short meaningful headings are retained with their confidence flag; page-number-only noise is not searchable text. OCR has no font-size information, so short lines must not be assigned invented heading typography.

Reader contents sampling lends its ref-held document to OCR. The OCR engine must not dispose the reader-owned document or stage another full PDF copy. Sampling is explicit, local, cancellable, and bounded to the first 16 pages.

The reader limits its image cache to 48 MiB and rendered page dimensions to 3000 pixels. These limits apply to rendered images, not total process memory. PDFium, document data and platform OCR have additional memory costs.

## Knowledge-base publication and identity

Jobs persist Pending, Extracting, Processing, Indexing, Completed, Partial or Failed. Leaving the page or backgrounding cancels safely. After process death, an abandoned job becomes retryable failure; an existing usable index remains available.

Build each source separately. Keep its path, SHA-256, byte count, page count and outcome. Chunk IDs include a source prefix; page numbers remain local to each PDF. A nonempty source index is useful without AI knowledge-point extraction, which is an explicit optional action. Report its AI-processed count separately.

Publication writes and verifies a staging generation, then uses same-parent folder moves and a recovery journal. Interrupted publication can restore the previous generation. An all-empty or all-failed build must not replace a usable index. Preserve unknown fields and reject unknown future schemas rather than overwriting them.

The Book's stable tree ID owns the index. Project folder binding deduplicates by Book ID as well as path, so rename and rebuild preserve a single folder identity and chat scope.

## Reading and contents

The PDF viewer owns scroll, pan and pinch gestures. Mobile text selection is an explicit tool. Toolbar visibility and page counters do not recreate the viewer. Double-tap zoom is implemented explicitly because this resolved pdfrx version forwards the event without supplying a default zoom action.

Persist normalized viewport position and relative zoom. Restore only after progressive page-size measurement has completed and the resulting layout has settled; placeholder page sizes otherwise cause position or zoom drift. Loading page geometry is not rasterizing the whole book.

Use embedded hierarchical outlines first, independently of the knowledge base. Generated contents are a reviewable draft. Contents-table rows are not headings located on the contents page. Native text-layer page references require a consistent printed-to-physical offset. OCR contents digits cannot establish distant page destinations; OCR contributes actual headings seen on sampled physical pages. With insufficient evidence, return no reliable contents rather than inventing entries.

## Retrieval and conversation cycles

Normalize query and source case consistently. Generic answer-format instructions must not dominate textbook subject terms. Chat retrieval is bounded to three passages per folder, with a character budget. Every passage label contains its actual source PDF path and physical page range. The model is instructed to attach each claim to the corresponding source page and include a short supporting quotation.

Each general, project-wide and textbook-folder chat owns a separate five-hour cycle. Persist the first user's timestamp. On the next valid Send after expiry, save the old chat, begin a new one, and send only the fresh conversation plus current knowledge-base evidence. Do not use a timer to interrupt generation or discard history. For legacy chats without message timestamps, use existing persisted chat metadata conservatively; do not fabricate an exact historical first-message time.

Manual New Chat persists an empty draft pointer, not an empty history file. Serialize scope switches, restoration and send preparation so rapid actions cannot mix folder histories. Unknown chat metadata is retained.

## Language and existing data

Application labels use English; Settings and its settings subpages retain Chinese localizations. Shared labels live in `lib/l10n/app_text.dart`. Legacy app-owned labels receive display aliases without rewriting saved records. Legacy Chinese mastery-count keys are readable alongside English keys, with unknown keys preserved.

Do not translate user Book/Note names, PDF names, bodies, chat messages or model responses. Recording, transcription and storage algorithms are outside this change; only their displayed labels and errors are translated.

## Validation boundaries

Keep automatic tests, emulator actions, Windows actions and physical-device acceptance distinct. A full scanned-textbook build must be checked for nonempty text, source/page integrity, checksums and actual retrieval. Successful compilation or absence of a crash alone does not establish acceptance. Without physical Android verification, distribute a Candidate and preserve prior packages and data backups.


## Build 43 validation (2026-11-07)

Candidate 1.4.2+43: Flutter analysis clean; 237 tests passed, 2 existing skips; 14 release-guard tests and editor checks passed. Windows installer, portable, ARM64 APK and universal APK verified.

Build38 completed a real 385-page scan: 382 pages with text and 723 nonempty chunks. The short-title defect was fixed and its three actual pages verified within native mixed-source builds. Build43's full rerun was cancelled near page204 at the user's request; the old index remains byte-identical and searchable. No final-build complete 385-page scan is claimed. Both platforms rebuilt the mixed Book in43 with13/13 readable pages and isolated the damaged PDF, retaining one project folder per stable Book ID. Windows imported a PDF through the OS picker and built an8-page source index.

Real Windows AI calls (3 total) verified actual PDF page100 citations after retrieval repairs. No further paid call was needed. A six-hour chat fixture verified rollover without old context; old messages remain available, and empty drafts do not create empty history files.

Original notes, media, chats, settings, protected key and textbook hash were audited against the pre-change backup. Installer and portable upgrades preserve existing data. No physical Android phone was available. The global release gate stays Candidate; unrelated historical manual acceptance is not claimed. Detailed evidence is delivered in outputs/Recording-1.4.2-build43-candidate.
