# Changelog

## 2026-12-14

- Added full-work retrieval, chapter listings and downloadable HTML support for offline readers.
- Added `AO3.isWorkPubliclyReadable(_:)` to check anonymous access without using signed-in cookies or populating the reader cache. The check respects rate limits and Retry-After responses.
- Consolidated paginated user listings and updated authentication, search URL construction and error handling.
- Reworked parsing for work metadata, blurbs, chapter content and search results.
- Rebuilt chapter rendering around a UIKit controller with dual-pane support, configurable font designs and shared layout metrics.
- Updated HTML segmentation, attributed text, CSS and work skin handling. Replaced legacy block views with native text and embedded web segments.
