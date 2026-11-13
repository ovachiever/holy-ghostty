import AppKit
import SwiftUI
import Testing
@testable import Ghostty

/// 2026-11-12: scrolling the restore sheet with 110 rows hung the app for
/// 41 s inside SwiftUI's layout pass. The sheet declared only a minimum
/// size, so its height was the lazy stack's estimate of its rows. These
/// measure both halves: the old frame's size follows the row count, the
/// sheet's sizing does not.
struct HolyRestoreSheetSizingTests {
    @MainActor private func list(rows: Int) -> some View {
        ScrollView {
            LazyVStack(spacing: 1) {
                ForEach(0 ..< rows, id: \.self) { index in
                    Text("row \(index)").frame(height: 40)
                }
            }
        }
    }

    @MainActor private func fittingHeight(_ view: some View) -> CGFloat {
        let hosting = NSHostingView(rootView: view)
        hosting.layoutSubtreeIfNeeded()
        return hosting.fittingSize.height
    }

    @Test @MainActor func minimumOnlyFrameTakesItsHeightFromTheRows() {
        let few = fittingHeight(list(rows: 20).frame(minWidth: 760, minHeight: 480))
        let many = fittingHeight(list(rows: 200).frame(minWidth: 760, minHeight: 480))
        #expect(many > few, "the defect's premise: content drives the sheet height")
    }

    @Test @MainActor func sheetSizingIgnoresTheRows() {
        let few = fittingHeight(list(rows: 20).holyRestoreSheetSizing(visibleScreenHeight: 1_000))
        let many = fittingHeight(list(rows: 200).holyRestoreSheetSizing(visibleScreenHeight: 1_000))
        #expect(few == 800)
        #expect(many == 800)
    }

    @Test func idealHeightNeverDropsBelowTheMinimum() {
        #expect(HolyRestoreSheetSizing.idealSize(visibleScreenHeight: nil) == HolyRestoreSheetSizing.minimumSize)
        #expect(HolyRestoreSheetSizing.idealSize(visibleScreenHeight: 300).height == 480)
    }
}
