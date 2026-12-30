#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
# SwiftPM targets only. Explicit suites avoid all desktop automation and
# clipboard tests. No app launch, permissions probe or window enumeration.
swift test --filter 'LivePinTests|PinStreamOwnerTests|PinPlacementTests|MosaicTests|EditorDocumentTests|EditorHandoffCoordinatorTests|AnnotationHandoffTests|RectangleMarkupTests|TextAnnotationTests|ArrowTests|MenuBarConfigurationTests|ShotToolbarTests|RegionCaptureSessionTests'
