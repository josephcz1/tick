import AppKit
import SwiftUI
import TickCore

/// Every number and colour in the visual spec, in one place.
///
/// The spec's values are exact, not approximate: a row is 34 pt, never "about 34".
/// Anything the spec does not name is derived from something it does - the gap after the
/// checkbox, for instance, is whatever makes the title start at the separator inset - so
/// there is one source of truth per measurement and no drift between views.
///
/// Owned by the list agent, consumed by the list and the capture bar.
enum Theme {
    // MARK: - Window

    /// "Window 420 x 640 minimum, restoring its frame." With the sidebar showing, the
    /// minimum width grows by the sidebar and its rule, so the list never gets narrower.
    static let windowMinWidth: CGFloat = 420
    static let windowMinHeight: CGFloat = 640

    // MARK: - Sidebar

    /// About 200 pt, like Notes' and Mail's: room for a page name and its count.
    static let sidebarWidth: CGFloat = 200
    static let sidebarRuleWidth: CGFloat = 1
    static let sidebarInsetX: CGFloat = 8
    static let sidebarTopPadding: CGFloat = 6
    static let sidebarRowHeight: CGFloat = 28
    static let sidebarRowSpacing: CGFloat = 1
    static let sidebarRowRadius: CGFloat = 6
    static let sidebarRowPaddingX: CGFloat = 8
    static let sidebarIconSize: CGFloat = 15
    static let sidebarIconGap: CGFloat = 8
    static let sidebarDotSize: CGFloat = 8
    static let sidebarCountFontSize: CGFloat = 11.5
    static let sidebarGroupFontSize: CGFloat = 10.5
    static let sidebarGroupTopPadding: CGFloat = 14
    static let sidebarGroupBottomPadding: CGFloat = 4
    static let sidebarSyncBottomPadding: CGFloat = 10
    /// The selected row's fill, a neutral like the system's unemphasized selection: the
    /// accent stays for the list's selection.
    static let sidebarSelectionOpacity: Double = 0.085
    static let sidebarHoverOpacity: Double = 0.045
    static let sidebarDisabledOpacity: Double = 0.45

    /// The window's minimum width with the sidebar showing or hidden.
    static func windowMinWidth(sidebar: Bool) -> CGFloat {
        windowMinWidth + (sidebar ? sidebarWidth + sidebarRuleWidth : 0)
    }

    // MARK: - Rows

    /// "Row height 34 pt."
    static let rowHeight: CGFloat = 34

    /// Left gutter before the checkbox. Chosen so the title lands on ``separatorInset``.
    static let rowLeadingPadding: CGFloat = 12

    /// Right gutter at a row's end, mirroring the leading one. A task's row ends with the
    /// `+`'s slot after its date column (``dateColumnTrailingInset``).
    static let rowTrailingPadding: CGFloat = 12

    /// The title's point size. Not in the spec; the macOS control size for a list row.
    static let rowTitleSize: CGFloat = 13

    // MARK: - Selection

    /// "Selection is a 5 pt rounded rect in accent at 9 % opacity."
    static let selectionRadius: CGFloat = 5
    static let selectionOpacity: Double = 0.09

    /// Insets on the selection rect itself, so the corner radius reads as a pill inside
    /// the row rather than running into the window edge. Not in the spec.
    static let selectionInsetX: CGFloat = 6
    static let selectionInsetY: CGFloat = 1

    // MARK: - Checkbox

    /// "Checkbox is a 15 pt circle, 1.25 pt stroke."
    static let checkboxDiameter: CGFloat = 15
    static let checkboxStroke: CGFloat = 1.25

    /// The white check drawn inside the filled circle when a task is complete.
    static let checkboxGlyphSize: CGFloat = 8.5

    /// Derived, not chosen: whatever puts the title exactly on ``separatorInset``.
    static let checkboxTrailingGap: CGFloat = separatorInset - rowLeadingPadding - checkboxDiameter

    /// How far past its frame, at each end, a plain SwiftUI text field scrolls the text
    /// being typed: its `NSTextField` is 2 pt wider than the frame and its field editor
    /// 2 pt wider again. Measured, not chosen. A title edited in place ends this much
    /// short of its place and is clipped to it, so the text scrolls only where the title
    /// is drawn and the caret at its end stays in view (``View/keptToTheTitlesPlace()``).
    static let fieldEditorOverhang: CGFloat = 4

    /// Half the caret's width: macOS draws it 2 pt wide, centred on the gap between two
    /// letters, so a caret before the first letter or after the last reaches this far past
    /// the text. Measured on screen, not chosen.
    static let caretHalfWidth: CGFloat = 1

    // MARK: - Separator

    /// "Separator is a 1 pt hairline at 5.5 % opacity, inset 34 pt from the left so it
    /// starts after the checkbox. Suppressed above and below a selected row."
    static let separatorHeight: CGFloat = 1
    static let separatorOpacity: Double = 0.055
    static let separatorInset: CGFloat = 34

    // MARK: - Date column

    /// "Date column is 76 pt wide, right-aligned, 11.5 pt, tabular figures. Never monospace."
    ///
    /// The one deliberate piece of structure in an otherwise soft design: it sits at a
    /// fixed x on every row, including rows with no date, where it shows nothing and is
    /// just as clickable.
    static let dateColumnWidth: CGFloat = 76
    static let dateFontSize: CGFloat = 11.5

    /// The date column never wraps; a long localized date shrinks a little instead.
    static let dateMinimumScale: CGFloat = 0.8

    // MARK: - Carry badge

    /// "The carry badge sits immediately left of the date column: the number of days the
    /// task has been put off, 10.5 pt semibold, in a 4 pt rounded box that starts pale
    /// yellow and turns red the longer the task waits."
    static let carryFontSize: CGFloat = 10.5
    static let carryCornerRadius: CGFloat = 4

    /// Padding inside the badge's box, the narrowest the box gets (so a one-digit count is
    /// not a sliver), and the gap to the date column.
    static let carryPaddingX: CGFloat = 4
    static let carryPaddingY: CGFloat = 1
    static let carryMinWidth: CGFloat = 17
    static let carryTrailingGap: CGFloat = 6

    // MARK: - Section headers

    /// "Section headers float with 16 pt of air above and 6 pt below. 11 pt, bold,
    /// uppercase, 0.1 em tracking, secondary colour, with the resolved date and a count."
    static let sectionHeaderTopPadding: CGFloat = 16
    static let sectionHeaderBottomPadding: CGFloat = 6
    static let sectionHeaderFontSize: CGFloat = 11

    /// 0.1 em at 11 pt. `Font.tracking` takes points, so the em has to be resolved here.
    static let sectionHeaderTracking: CGFloat = sectionHeaderFontSize * 0.1

    /// The header's text box. Fixed, so the whole list's geometry stays computable
    /// without measuring anything.
    static let sectionHeaderContentHeight: CGFloat = 18

    /// Total height a header occupies in the stack: 16 + 18 + 6.
    static let sectionHeaderHeight: CGFloat =
        sectionHeaderTopPadding + sectionHeaderContentHeight + sectionHeaderBottomPadding

    /// The disclosure chevron lives in the gutter between the leading edge and the title,
    /// so a collapsible header's title stays on the same x as every row title.
    static let sectionHeaderGutter: CGFloat = separatorInset - rowLeadingPadding
    static let sectionHeaderChevronSize: CGFloat = 9

    // MARK: - Capture bar (consumed by the capture-bar agent)

    /// "Capture field has a 7 pt radius and a 1 pt border that turns accent when focused.
    /// The parse preview is a 5 pt rounded chip in accent at 9 %."
    ///
    /// There is no focus glow: a blurred accent shadow hazed the typed text too.
    static let captureCornerRadius: CGFloat = 7
    static let captureBorderWidth: CGFloat = 1
    static let captureChipCornerRadius: CGFloat = 5
    static let captureChipOpacity: Double = 0.09
    /// The chip under the pointer, or with its date popover open: it is a button.
    static let captureChipHoverOpacity: Double = 0.16
    static let captureFontSize: CGFloat = 13
    static let captureFieldHeight: CGFloat = 28
    static let capturePaddingX: CGFloat = 12
    static let capturePaddingY: CGFloat = 8

    /// The unfocused border. The spec names the focused treatment only, so the resting
    /// state is a quiet hairline that the accent ring replaces on focus.
    static let captureBorderOpacity: Double = 0.18
    static let captureChipFontSize: CGFloat = 11

    /// The most of the capture line the chip may take, so the field always keeps the
    /// larger part to type in: at the 420 pt minimum window the chip stops at about 170 pt
    /// and the field keeps about 200 pt.
    static let captureChipMaxFraction: CGFloat = 0.45

    /// Between the capture field and the search field under it, while a search is open.
    static let captureStackSpacing: CGFloat = 5

    // MARK: - Date popover

    /// The popover is not in the visual spec's measurement list, so its numbers derive
    /// from the ones that are: rows reuse the selection radius and the accent fill, and
    /// the month grid is seven columns sharing the popover's width, each day's box
    /// ``popoverCellWidth`` wide in the middle of its column.
    static let popoverWidth: CGFloat = 268
    static let popoverRowRadius: CGFloat = selectionRadius
    static let popoverAccentOpacity: Double = selectionOpacity
    static let popoverCellWidth: CGFloat = 30
    static let popoverCellHeight: CGFloat = 26
    static let popoverPresetFontSize: CGFloat = 12.5
    static let popoverCellFontSize: CGFloat = 11.5
    static let popoverHeaderFontSize: CGFloat = 11

    // MARK: - Tags

    /// A `#tag` label after a row's title, borrowing the carry badge's radius and padding.
    /// Its text is the tag's colour; hovering fills it with that colour at
    /// ``tagFillOpacity``.
    static let tagFontSize: CGFloat = 11
    static let tagPaddingX: CGFloat = 5
    static let tagPaddingY: CGFloat = 1
    static let tagFillOpacity: Double = 0.13
    static let tagSpacing: CGFloat = 4
    static let tagLeadingGap: CGFloat = 6

    // MARK: - Notes

    /// The notes box borrows from the date popover: the same padding and header size,
    /// a little wider because links are long, and body text at the row's title size.
    static let notesWidth: CGFloat = 320
    static let notesHeight: CGFloat = 150
    static let notesFontSize: CGFloat = rowTitleSize
    static let notesPadding: CGFloat = 10
    /// The icon a row shows when it has notes. Quiet: tertiary grey.
    static let notesIconSize: CGFloat = 10.5
    static let notesIconLeadingGap: CGFloat = 6
    static let notesSymbol = "note.text"

    // MARK: - Subtask rows

    /// A subtask's row under its task: shorter than a task's row, with a checkbox and a
    /// title a size down, indented one checkbox and its gap so its checkbox starts where
    /// the task's title does. The subtasks read as part of the task above them.
    static let subtaskRowHeight: CGFloat = 28
    static let subtaskIndent: CGFloat = checkboxDiameter + checkboxTrailingGap
    static let subtaskCheckboxDiameter: CGFloat = 12
    static let subtaskCheckboxGlyphSize: CGFloat = 7
    static let subtaskTitleSize: CGFloat = 12

    // MARK: - Adding a subtask

    /// The `+` on an open task's row while the pointer is over it: a secondary glyph in an
    /// 18 pt box in a slot of its own at the row's trailing edge, after the date column.
    /// Every task's row keeps the slot, shown or not, dated or not, so the `+` is at one x
    /// on every row and the date column never moves when it appears. Hovering the `+` tints
    /// its box like a key cap.
    static let addSubtaskSymbol = "plus"
    static let addSubtaskButtonSize: CGFloat = 18
    static let addSubtaskGlyphSize: CGFloat = 11
    static let addSubtaskHoverOpacity: Double = keyCapFillOpacity

    /// Between the date column and the `+`'s box: the gap a badge keeps from the date.
    static let addSubtaskLeadingGap: CGFloat = carryTrailingGap

    /// From the row's trailing edge to the end of the `+`'s box: the gutter and 10 pt more,
    /// so the box clears the overlay scroller a scroll shows, drawn 2 to 9 pt from the edge
    /// and wider while hovered. Joseph: the `+` "is a little bit too close to the scrollbar
    /// when you scroll it's unwieldy".
    static let addSubtaskTrailingInset: CGFloat = rowTrailingPadding + 10

    /// From the row's trailing edge to the date column's right edge, the same on every
    /// task's row: the `+`'s trailing inset, its box and the gap before it. A header's count
    /// ends here too.
    static let dateColumnTrailingInset: CGFloat = addSubtaskTrailingInset + addSubtaskButtonSize + addSubtaskLeadingGap

    /// The add row's checkbox ring, fainter than a subtask's until it is one.
    static let subtaskDraftRingOpacity: Double = 0.5

    // MARK: - Page header

    /// A page's header, above its list at a fixed height so rows stay 34 pt: the dot sits
    /// where a row's checkbox does and the name starts where a row's title does.
    static let pageHeaderTopPadding: CGFloat = 14
    static let pageHeaderBottomPadding: CGFloat = 10
    static let pageHeaderTitleSize: CGFloat = 20
    static let pageHeaderDotSize: CGFloat = 10

    /// After the name, the page's study this week in quiet secondary text on the name's
    /// baseline, `3h 20m this week`, then its timer button: a play glyph in a circle that
    /// tints like a key cap when hovered, and while the page's session runs, a capsule in
    /// accent at 9 % with a stop glyph and the running clock, the timer's one colour.
    static let pageStudyFontSize: CGFloat = 12
    /// Between the name and what follows it.
    static let pageStudyNameGap: CGFloat = 10
    /// Between the week's total and the timer button.
    static let pageStudyButtonGap: CGFloat = 6
    static let pageTimerHeight: CGFloat = 20
    static let pageTimerGlyphSize: CGFloat = 9
    static let pageTimerPaddingX: CGFloat = 7
    static let pageTimerGlyphGap: CGFloat = 4
    static let pageTimerHoverOpacity: Double = keyCapFillOpacity
    static let pageTimerRunningOpacity: Double = captureChipOpacity
    static let pageTimerRunningHoverOpacity: Double = 0.15

    // MARK: - Study view

    /// The Study view, on the list's background: the clock, the week's lines, a day's
    /// sessions and Details, under headers drawn as the list's are. Its text starts where
    /// row titles do.
    /// A class's row and a session's row.
    static let studyClassRowHeight: CGFloat = 26
    static let studySessionRowHeight: CGFloat = 30
    static let studyDotSize: CGFloat = sidebarDotSize
    static let studyTimeFontSize: CGFloat = pageStudyFontSize
    /// The graphic's hour lines, today's column, and a hovered or picked block.
    static let studyGridLineOpacity: Double = 0.09
    static let studyTodayColumnOpacity: Double = 0.04
    static let studyTodayColumnRadius: CGFloat = 5
    static let studyAxisFontSize: CGFloat = 10
    static let studyColumnFontSize: CGFloat = 10.5
    static let studyPickedRingWidth: CGFloat = 1.5
    static let studyHoverDim: Double = 0.75
    /// The hovered block's callout.
    static let studyCalloutRadius: CGFloat = 6
    static let studyCalloutPaddingX: CGFloat = 8
    static let studyCalloutPaddingY: CGFloat = 5
    /// The day and week headers' arrows, tinted like a key cap when hovered.
    static let studyStepperSize: CGFloat = 18
    static let studyStepperGlyphSize: CGFloat = 9
    static let studyStepperRadius: CGFloat = 4
    static let studyBottomPadding: CGFloat = 20

    /// The week's lines: a 16 pt axis of hour labels, then a 20 pt line a day, 4 pt apart,
    /// each its day's label in a 52 pt column and its strip, a track of primary at 5 % with
    /// a 5 pt radius, its picked day's at 9 %; a block is inset 4 pt top and bottom with a
    /// 3 pt radius. An hour label wants about 40 pt to itself.
    static let studyLaneAxisHeight: CGFloat = 16
    static let studyLaneHeight: CGFloat = 20
    static let studyLaneGap: CGFloat = 4
    static let studyLaneLabelWidth: CGFloat = 52
    static let studyLaneRadius: CGFloat = 5
    static let studyLaneTrackOpacity: Double = 0.05
    static let studyLanePickedOpacity: Double = 0.09
    static let studyLaneBlockInsetY: CGFloat = 4
    /// The least height of a row when a day's sessions overlap; the line grows for more.
    static let studyLaneRowMinHeight: CGFloat = 7
    static let studyLaneBlockRadius: CGFloat = 3
    static let studyLaneTickRoom: CGFloat = 40
    /// The legend under the lines: a 14 x 6 pt swatch before each class's name.
    static let studyLegendSpacing: CGFloat = 16
    static let studyLegendSwatchWidth: CGFloat = 14
    static let studyLegendSwatchHeight: CGFloat = 6
    /// Figures: the week header's total, the Details' totals, and the columns a session's
    /// from and to and a class's time take.
    static let studyHeaderFigureSize: CGFloat = 13
    static let studySummaryFigureSize: CGFloat = 15
    static let studySummarySpacing: CGFloat = 22
    static let studyRangeColumnWidth: CGFloat = 132
    static let studyDurationColumnWidth: CGFloat = 64
    /// A class's bar in Details: 5 pt high, up to 96 pt long.
    static let studyClassBarWidth: CGFloat = 96
    static let studyClassBarHeight: CGFloat = 5

    /// The plus of the day list's `Add Time…` row.
    static let studyAddTimeGlyphSize: CGFloat = 11

    // The clock, at the top of the Study view, centred and alone above a hairline: the
    // class picker, the Stopwatch | Timer switch and, for a timer, its length; then large
    // digits, one round Start or Stop, and one quiet line of keys.
    static let studyClockTopPadding: CGFloat = 22
    static let studyClockBottomPadding: CGFloat = 22
    /// Between the controls, the digits, the button and the line of keys.
    static let studyClockGap: CGFloat = 16
    static let studyClockHintGap: CGFloat = 14
    /// Between the controls on their row, and between their rows when they wrap.
    static let studyClockControlSpacing: CGFloat = 10
    static let studyClockControlRowSpacing: CGFloat = 8
    /// The class button and the length stepper share one bezel: 22 pt high, as the
    /// segmented switch between them is, with a 6 pt radius, the control colour over a
    /// hairline border, as a pop-up button is drawn.
    static let studyControlHeight: CGFloat = 22
    static let studyControlRadius: CGFloat = 6
    static let studyControlFontSize: CGFloat = 13
    static let studyControlFill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.227, green: 0.227, blue: 0.239, alpha: 1)
            : NSColor.white
    })
    static let studyControlBorder = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.13)
            : NSColor(white: 0, alpha: 0.16)
    })
    static let studyControlShadowOpacity: Double = 0.06
    /// The class button, a title rather than a pop-up: the class's name in 15 pt semibold,
    /// then a small secondary chevron, with no bezel, only a faint rounded tint while
    /// hovered or pressed. It gives way at its end past ``studyClassButtonMaxWidth``.
    /// Joseph, of the pop-up button it replaced: "the drop down is fine but the initial
    /// thing is bad".
    static let studyClassButtonMaxWidth: CGFloat = 230
    static let studyClassTitleFontSize: CGFloat = 15
    static let studyClassTitleHeight: CGFloat = 26
    static let studyClassTitlePaddingX: CGFloat = 8
    static let studyClassChevronSize: CGFloat = 9
    static let studyClassChevronGap: CGFloat = 5
    static let studyClassHoverOpacity: Double = 0.06
    static let studyClassPressedOpacity: Double = 0.11
    /// The length stepper: `-` and `+` 24 pt wide either side of a value wide enough for
    /// `1 hr 15 min`, which can also be typed.
    static let studyLengthButtonWidth: CGFloat = 24
    static let studyLengthValueWidth: CGFloat = 86
    /// The digits: large, light, every digit the same width, so they never jiggle.
    static let studyDialFontSize: CGFloat = 64
    /// The one round button: 76 pt, accent with `Start` while idle and red with `Stop`
    /// while running, ringed 1.5 pt in its own colour 4 pt out from its edge.
    static let studyStartDiameter: CGFloat = 76
    static let studyStartFontSize: CGFloat = 15
    static let studyStartRingGap: CGFloat = 4
    static let studyStartRingWidth: CGFloat = 1.5
    static let studyStop = Color(nsColor: .systemRed)
    /// The line under the button: the keys while idle, `Done` at zero.
    static let studyClockHintFontSize: CGFloat = 11
    static let studyClockHintHeight: CGFloat = 14
    /// The class picker: a popover 260 pt wide, its find field and its rows 26 pt high.
    static let studyPickerWidth: CGFloat = 260
    static let studyPickerPadding: CGFloat = 6
    static let studyPickerRowHeight: CGFloat = 26
    static let studyPickerRowRadius: CGFloat = 5
    static let studyPickerMaxRows = 10
    static let studyPickerCheckWidth: CGFloat = 12

    // The session editor, Edit Session… and Add Time…: a sheet on the window.
    static let sessionEditorWidth: CGFloat = 500
    static let sessionEditorPadding: CGFloat = 20
    static let sessionEditorRowSpacing: CGFloat = 12
    static let sessionEditorLabelGap: CGFloat = 10
    /// The fields' column, the sheet's width less its padding, the labels and the gap, so
    /// the line under the fields and a running session's words have the room there is.
    static let sessionEditorFieldsWidth: CGFloat = 404
    static let sessionEditorClassWidth: CGFloat = 240
    /// Room for two lines of the status under the fields, so the sheet keeps its height
    /// whether it shows a length, a note or why it cannot save.
    static let sessionEditorStatusHeight: CGFloat = 32
    /// The editor's own controls, the class, the day and the times: taller than the
    /// clock's, on its bezel; a time's value between its `-` and `+`.
    static let sessionControlHeight: CGFloat = 28
    static let sessionTimeValueWidth: CGFloat = 76

    /// The editor's track: an 18 pt axis of hours between two arrows, over a 48 pt strip,
    /// primary at 5 % with an 8 pt radius, hatched past now; the session a block inset 5 pt
    /// with a 6 pt radius, its class and length on it in 11 pt semibold where they fit, and
    /// a 2.5 x 16 pt grip 5 pt inside either end; the day's other sessions grey at 16 %.
    /// Half hours get a short line where an hour has 56 pt; a notch of a mouse's wheel moves
    /// the window 8 pt.
    static let sessionTrackAxisHeight: CGFloat = 18
    static let sessionTrackHeight: CGFloat = 48
    static let sessionTrackRadius: CGFloat = 8
    static let sessionTrackOpacity: Double = 0.05
    /// What the strip's 5 % lies on, the sheet's own background, so a block's ground looks as
    /// the empty strip does.
    static let sessionTrackGround = Color(nsColor: .windowBackgroundColor)
    static let sessionTrackHatchGap: CGFloat = 5
    static let sessionTrackHatchOpacity: Double = 0.07
    static let sessionTrackBlockInset: CGFloat = 5
    static let sessionTrackBlockRadius: CGFloat = 6
    static let sessionTrackOtherOpacity: Double = 0.16
    static let sessionTrackGripInset: CGFloat = 5
    static let sessionTrackGripWidth: CGFloat = 2.5
    static let sessionTrackGripHeight: CGFloat = 16
    static let sessionTrackLabelSize: CGFloat = 11
    static let sessionTrackHalfHourRoom: CGFloat = 56
    static let sessionTrackWheelStep: CGFloat = 8

    // MARK: - Shortcut sheet

    /// The sheet is not in the visual spec's measurement list either, so it borrows:
    /// group labels are section headers, descriptions are row titles a size down, and
    /// key caps take the carry badge's 4 pt radius. Everything is a system grey.
    static let shortcutSheetMaxWidth: CGFloat = 360
    static let shortcutSheetMargin: CGFloat = 16
    static let shortcutSheetPadding: CGFloat = 16
    static let shortcutSheetCornerRadius: CGFloat = 10
    static let shortcutSheetTitleSize: CGFloat = 13
    static let shortcutSheetHintSize: CGFloat = 10.5
    static let shortcutSheetRowHeight: CGFloat = 20
    static let shortcutSheetDescriptionSize: CGFloat = 12
    static let shortcutSheetGroupTopPadding: CGFloat = 12
    static let shortcutSheetGroupBottomPadding: CGFloat = 3
    /// Title to the hairline that appears when the list is too tall and scrolls.
    static let shortcutSheetHeaderRulePadding: CGFloat = 10

    /// The dimmed window behind the sheet, and the sheet's own edge.
    static let shortcutSheetScrimOpacity: Double = 0.18
    static let shortcutSheetBorderOpacity: Double = 0.10
    static let shortcutSheetShadowOpacity: Double = 0.22
    static let shortcutSheetShadowRadius: CGFloat = 18

    /// One key cap: a small rounded rect in a neutral fill with a hairline edge.
    static let keyCapFontSize: CGFloat = 11
    static let keyCapHeight: CGFloat = 17
    static let keyCapMinWidth: CGFloat = 19
    static let keyCapPaddingX: CGFloat = 5
    static let keyCapCornerRadius: CGFloat = carryCornerRadius
    static let keyCapFillOpacity: Double = 0.07
    static let keyCapBorderOpacity: Double = 0.10
    static let keyCapSpacing: CGFloat = 4

    // MARK: - Footer

    /// "Footer is a 1 pt top rule over the bar background, 11 pt."
    static let footerRuleHeight: CGFloat = 1
    static let footerFontSize: CGFloat = 11
    static let footerHeight: CGFloat = 24
    static let footerPaddingX: CGFloat = 12

    // MARK: - Drag and drop

    /// How far the pointer travels before a press becomes a reorder rather than a click.
    static let dragMinimumDistance: CGFloat = 4

    /// How lifted the dragged row looks while it is in the air. It stays opaque, so the
    /// rows it passes over never show through its subtasks.
    static let dragShadowRadius: CGFloat = 8
    /// Black at 18 % on the light list, and darker on the dark one, where 18 % left the
    /// block's edges all but lost against a list almost its own colour.
    static let dragShadowColor = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return NSColor.black.withAlphaComponent(isDark ? 0.6 : 0.18)
    })

    /// Autoscroll starts when the pointer comes within this much of a viewport edge and
    /// ramps linearly to ``autoscrollMaxSpeed`` at the very edge.
    static let autoscrollEdgeInset: CGFloat = 28
    static let autoscrollMaxSpeed: CGFloat = 900
    static let autoscrollTick: Duration = .milliseconds(12)

    // MARK: - Colour
    //
    // Colour is used for exactly four things: the system accent (which also outlines a
    // deadline's countdown and marks the running study timer), red for a time that has already passed today or a missed
    // deadline, the yellow-to-red carry badge, and the tag palette, which keeps clear of
    // all three so a tag never reads as a warning or a selection.

    /// The system accent, whatever the user picked in System Settings.
    static let accent = Color.accentColor

    /// A time that has already passed today or a missed deadline, and only those.
    static let pastDue = Color(nsColor: .systemRed)

    /// The countdown box's accent outline, a hair heavier than a hairline so it holds its
    /// own beside the filled carry badges.
    static let deadlineOutlineWidth: CGFloat = 1

    /// The carry badge warms from pale yellow at one day to red at this many days or more.
    static let carryRedDays = 7

    /// How far along the yellow-to-red ramp a badge for `days` sits: 0 at one day, 1 at
    /// ``carryRedDays`` or more.
    static func carryHeat(days: Int) -> Double {
        let span = Double(carryRedDays - 1)
        return min(1, max(0, Double(days - 1) / span))
    }

    /// The carry badge's number and box colours for a task put off `days` days.
    ///
    /// Three hand-tuned stops per appearance - yellow, orange, red - blended in between, so
    /// every extra day is a visible step warmer. The text is a deeper shade of the box in
    /// light mode and a lighter one in dark mode, so 10.5 pt semibold stays legible on both.
    static func carryColors(days: Int) -> (text: Color, fill: Color) {
        let heat = carryHeat(days: days)
        return (
            Color(nsColor: NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                return blend(isDark ? carryTextDark : carryTextLight, at: heat, alpha: 1)
            }),
            Color(nsColor: NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                // Yellow reads paler than red at the same opacity, so it gets a little more.
                let alpha = isDark ? 0.20 : 0.22 - 0.07 * heat
                return blend(carryFill, at: heat, alpha: alpha)
            })
        )
    }

    private typealias RGB = (CGFloat, CGFloat, CGFloat)

    private static let carryTextLight: [RGB] = [(0.64, 0.46, 0.00), (0.76, 0.37, 0.02), (0.80, 0.15, 0.12)]
    private static let carryTextDark: [RGB] = [(1.00, 0.84, 0.32), (1.00, 0.66, 0.30), (1.00, 0.47, 0.43)]
    private static let carryFill: [RGB] = [(1.00, 0.80, 0.00), (1.00, 0.55, 0.00), (1.00, 0.23, 0.19)]

    /// The colour `heat` of the way along evenly spaced stops.
    private static func blend(_ stops: [RGB], at heat: Double, alpha: Double) -> NSColor {
        let position = CGFloat(heat) * CGFloat(stops.count - 1)
        let lower = min(Int(position), stops.count - 2)
        let fraction = position - CGFloat(lower)
        let from = stops[lower], to = stops[lower + 1]
        return NSColor(
            srgbRed: from.0 + (to.0 - from.0) * fraction,
            green: from.1 + (to.1 - from.1) * fraction,
            blue: from.2 + (to.2 - from.2) * fraction,
            alpha: CGFloat(alpha)
        )
    }

    /// The colours a `#tag` can wear, indexed by ``TagColors`` slot: on its row labels, its
    /// page's dot in the sidebar and its page's header.
    ///
    /// Green, teal, indigo, purple, magenta, brown and olive: no red, orange, amber or
    /// blue, which already mean past due, carried and the default accent. Hand-tuned per
    /// appearance like ``carryColors(days:)``, so 11 pt text stays legible on white and on black.
    static let tagPalette: [Color] = tagNSPalette.map { Color(nsColor: $0) }

    private static let tagNSPalette: [NSColor] = [
        tagColor(light: (0.10, 0.52, 0.24), dark: (0.42, 0.83, 0.52)),
        tagColor(light: (0.00, 0.48, 0.52), dark: (0.33, 0.80, 0.82)),
        tagColor(light: (0.30, 0.32, 0.82), dark: (0.60, 0.63, 1.00)),
        tagColor(light: (0.52, 0.24, 0.74), dark: (0.78, 0.58, 0.98)),
        tagColor(light: (0.72, 0.16, 0.52), dark: (0.98, 0.52, 0.80)),
        tagColor(light: (0.50, 0.36, 0.22), dark: (0.80, 0.65, 0.48)),
        tagColor(light: (0.40, 0.46, 0.06), dark: (0.73, 0.80, 0.36)),
    ]

    /// Each palette colour's name, in a page's Color menu.
    static let tagColorNames = ["Green", "Teal", "Indigo", "Purple", "Pink", "Brown", "Olive"]

    /// The colour for a tag's slot, or grey for a tag that has none.
    static func tagColor(slot: Int?) -> Color {
        guard let slot, tagPalette.indices.contains(slot) else { return .secondary }
        return tagPalette[slot]
    }

    /// The swatch beside a colour's name in a page's Color menu: a dot drawn in full
    /// colour, since a menu tints a template image. Drawn when shown, so it follows the
    /// menu's light or dark appearance.
    static func tagSwatch(slot: Int) -> NSImage {
        let color = tagNSPalette[slot]
        let image = NSImage(size: NSSize(width: tagSwatchSize, height: tagSwatchSize), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }

    /// A swatch's side in a menu, dot and margin.
    static let tagSwatchSize: CGFloat = 12

    private static func tagColor(
        light: (CGFloat, CGFloat, CGFloat),
        dark: (CGFloat, CGFloat, CGFloat)
    ) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let rgb = isDark ? dark : light
            return NSColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1.0)
        }
    }

    // MARK: - Neutrals
    //
    // Not colour in the sense above: these are the system greys the whole app is drawn in.

    /// The list surface. Opaque, because floating headers scroll over rows.
    static let listBackground = Color(nsColor: .controlBackgroundColor)

    /// The 1 pt hairline between rows.
    static let separatorColor = Color.primary.opacity(separatorOpacity)

    /// The rule above the footer. The system divider, not the row hairline.
    static let footerRuleColor = Color(nsColor: .separatorColor)

    /// The footer's text: the system's secondary label colour as a plain colour. The
    /// hierarchical `.secondary` over the bar material lost its grey on a status that
    /// changed under the footer's animation, and was drawn in the primary colour.
    static let footerTextColor = Color(nsColor: .secondaryLabelColor)

    // MARK: - Motion

    /// "The whole boundary is a single `RollDayForward` command, animated with
    /// `.snappy(duration: 0.22)`."
    static var rollAnimation: Animation { .snappy(duration: 0.22) }

    /// Selection and hover changes. Short enough to feel instant.
    static var selectionAnimation: Animation { .easeOut(duration: 0.08) }

    /// Scrolling a keyboard-selected row back into view.
    static var revealAnimation: Animation { .easeOut(duration: 0.12) }

    /// The rows parting for a dragged block, as its gap moves to where it would land.
    static var dragGapAnimation: Animation { .snappy(duration: 0.18) }

    /// A dropped block gliding the last few points into its gap, its shadow going with it.
    static var dropAnimation: Animation { .snappy(duration: 0.16) }

    /// A ticked-off row fading away where it is, whole, its checkbox filled; a row put back
    /// fading in. See ``TickAway``.
    static var tickAwayAnimation: Animation { .easeOut(duration: tickAwayDuration) }

    /// How long a ticked-off row takes to fade away, in seconds.
    static let tickAwayDuration: Double = 0.25

    /// The rows below a ticked-off row closing up over its place, once it has all but
    /// gone: by then it is drawn at 4 % and nothing is seen sliding over it.
    static var tickCloseAnimation: Animation { .easeOut(duration: tickCloseDuration).delay(tickCloseDelay) }

    /// How long the rows below wait for a ticked-off row to fade before closing up, and
    /// how long they take, in seconds.
    static let tickCloseDelay: Double = 0.2
    static let tickCloseDuration: Double = 0.2

    /// The rows parting for a row put back with `Cmd-Z`, as it fades in.
    static var reopenAnimation: Animation { .easeOut(duration: tickAwayDuration) }

    /// How long the rows move for after a tick or its undo, the longer of the fade and the
    /// close's delay and length, and a few frames to spare: what the other Mac's changes
    /// wait for (``TaskStore/rowMotionDuration``).
    static let tickMotionDuration: Duration = .seconds(max(tickAwayDuration, tickCloseDelay + tickCloseDuration))
        + .milliseconds(50)

    // MARK: - Coordinate spaces

    /// The scroll content's coordinate space. Drag maths happens entirely in here, so a
    /// gesture reading does not depend on how far the list has scrolled.
    static let listCoordinateSpace = "tick.list.content"
}

// MARK: - Date column text

/// The text of the fixed-width date column, and of the date beside a section header.
///
/// Pure, clock-injected and free of any view, so it can be reasoned about (and tested,
/// once the app target has a test target) without a window.
///
/// The shape is `day` for an all-day task and `day time` for a timed one, with the day
/// dropped entirely when the task is due today - the Today header has already said so,
/// and dropping it is what keeps `3:00 PM` inside 76 pt.
@MainActor
enum DateColumn {
    /// How many days before its deadline a row with a day speaks of the deadline instead,
    /// with the days left in a box. A row's own look: Today shows a deadline only on its
    /// day (``Lens/deadlineLeadDays``), and the Inbox shows it coming this way.
    static let deadlineCountdownDays = 3

    /// What sits immediately left of the date column, if anything.
    enum Badge: Equatable {
        /// Days the task has been put off, warming from yellow to red.
        case carry(Int)
        /// Whole days left before a deadline within ``deadlineCountdownDays``: an accent
        /// outline with accent text.
        case countdown(Int)
        /// Whole days since a missed deadline: past-due red fill.
        case missed(Int)
    }

    /// Everything the row's trailing edge shows, worked out once per render: the badge,
    /// the date's text and how loudly it speaks.
    struct Presentation: Equatable {
        var badge: Badge?
        var text: String
        var emphasis: Emphasis
    }

    static func presentation(for task: TickCore.Task, carriedDays: Int, now: Date, calendar: Calendar) -> Presentation {
        let state = DeadlineState(of: task, now: now, calendar: calendar)
        let deadline = showsDeadline(task, state: state)
        return Presentation(
            badge: badge(for: task, state: deadline ? state : nil, carriedDays: carriedDays),
            text: deadline ? task.deadline.map { deadlineText($0, state: state, now: now, calendar: calendar) } ?? ""
                : dayColumnText(for: task, now: now, calendar: calendar),
            emphasis: emphasis(of: task, state: deadline ? state : nil, now: now, calendar: calendar)
        )
    }

    /// `true` when the row speaks of its deadline rather than its day: it has only a
    /// deadline, or the deadline is near enough to be in Today, or missed.
    static func showsDeadline(_ task: TickCore.Task, now: Date, calendar: Calendar) -> Bool {
        showsDeadline(task, state: DeadlineState(of: task, now: now, calendar: calendar))
    }

    private static func showsDeadline(_ task: TickCore.Task, state: DeadlineState?) -> Bool {
        guard let state else { return false }
        guard task.dueAt != nil else { return true }
        if case .ahead(let days) = state { return days <= deadlineCountdownDays }
        return true
    }

    /// The badge for a row: the countdown or the missed count when the row speaks of its
    /// deadline, which takes the carry's place; otherwise the carry, from 1 day. A deadline
    /// due today, or one missed earlier today, shows no box: the date says it.
    static func badge(for task: TickCore.Task, carriedDays: Int, now: Date, calendar: Calendar) -> Badge? {
        let state = DeadlineState(of: task, now: now, calendar: calendar)
        return badge(for: task, state: showsDeadline(task, state: state) ? state : nil, carriedDays: carriedDays)
    }

    /// `state` is the deadline's when the row speaks of it, else `nil`.
    private static func badge(for task: TickCore.Task, state: DeadlineState?, carriedDays: Int) -> Badge? {
        if let state {
            switch state {
            case .ahead(let days): return days <= deadlineCountdownDays ? .countdown(days) : nil
            case .dueToday: return nil
            case .missed(let days): return days > 0 ? .missed(days) : nil
            }
        }
        return carriedDays > 0 ? .carry(carriedDays) : nil
    }

    /// How loudly a row's date speaks.
    enum Emphasis: Equatable {
        /// Past-due red: a time already passed today, or a missed deadline.
        case pastDue
        /// Primary text: a deadline due today, the most urgent thing short of a miss.
        case primary
        /// Secondary text: any other date.
        case secondary
    }

    static func emphasis(of task: TickCore.Task, now: Date, calendar: Calendar) -> Emphasis {
        let state = DeadlineState(of: task, now: now, calendar: calendar)
        return emphasis(of: task, state: showsDeadline(task, state: state) ? state : nil, now: now, calendar: calendar)
    }

    private static func emphasis(of task: TickCore.Task, state: DeadlineState?, now: Date, calendar: Calendar) -> Emphasis {
        if isPastDue(task, state: state, now: now, calendar: calendar) { return .pastDue }
        if state == .dueToday { return .primary }
        return .secondary
    }

    /// `true` when the date is past-due red: a time already passed today, or a missed
    /// deadline.
    static func isPastDue(_ task: TickCore.Task, now: Date, calendar: Calendar) -> Bool {
        let state = DeadlineState(of: task, now: now, calendar: calendar)
        return isPastDue(task, state: showsDeadline(task, state: state) ? state : nil, now: now, calendar: calendar)
    }

    private static func isPastDue(_ task: TickCore.Task, state: DeadlineState?, now: Date, calendar: Calendar) -> Bool {
        if let state { return state.isMissed }
        return Sectioning.isPastDue(task, now: now, calendar: calendar)
    }

    /// The column's text for one task, or nothing when it has no date: no date means no
    /// badge and no placeholder.
    ///
    /// A row that speaks of its deadline (``showsDeadline(_:now:calendar:)``) reads `due
    /// Fri`, `due today` or `due 3 PM` on the day, and `was due Fri` once missed.
    static func text(for task: TickCore.Task, now: Date, calendar: Calendar) -> String {
        presentation(for: task, carriedDays: 0, now: now, calendar: calendar).text
    }

    /// The day to do it: `Tomorrow`, `Fri`, `3 PM`, `Oct 15`, or nothing.
    private static func dayColumnText(for task: TickCore.Task, now: Date, calendar: Calendar) -> String {
        guard let dueAt = task.dueAt else { return "" }
        let days = dayDelta(from: now, to: dueAt, calendar: calendar)

        guard task.dueHasTime else {
            return dayText(dueAt, days: days, now: now, calendar: calendar, abbreviated: false)
        }

        let time = timeText(dueAt, calendar: calendar)
        guard days != 0 else { return time }
        let day = dayText(dueAt, days: days, now: now, calendar: calendar, abbreviated: true)
        return "\(day) \(time)"
    }

    /// The resolved date shown beside a section header, or `nil` for the headers that
    /// span a range or have no date at all.
    static func headerText(for section: TickCore.Section, now: Date, calendar: Calendar) -> String? {
        guard let date = Sectioning.headerDate(for: section, now: now, calendar: calendar) else {
            return nil
        }
        return formatter(template: "EEEdMMM", calendar: calendar).string(from: date)
    }

    /// A group's header: its title, and the date beside it when the title does not say it.
    ///
    /// The Inbox's days read `Tomorrow`, then `Mon 28` for the rest of the week; its months
    /// read `October`, with the year when it is not this one; No date reads `No date`.
    static func header(for group: ListGroup, now: Date, calendar: Calendar) -> (title: String, date: String?) {
        switch group {
        case .section(let section):
            return (section.title, headerText(for: section, now: now, calendar: calendar))
        case .day(let day):
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
            if calendar.isDate(day, inSameDayAs: tomorrow) {
                return ("Tomorrow", formatter(template: "EEEdMMM", calendar: calendar).string(from: day))
            }
            return (formatter(template: "EEEd", calendar: calendar).string(from: day), nil)
        case .month(let month):
            let sameYear = calendar.isDate(month, equalTo: now, toGranularity: .year)
            return (formatter(template: sameYear ? "LLLL" : "LLLLyyyy", calendar: calendar).string(from: month), nil)
        case .noDate, .page:
            return (group.title, nil)
        }
    }

    /// The carry badge's text: just the number of days. The caller decides whether to
    /// draw it at all.
    static func carryText(days: Int) -> String {
        "\(days)"
    }

    /// `due Fri`, `due today`, `due 3 PM`, `was due Fri`.
    static func deadlineText(_ deadline: ResolvedDate, now: Date, calendar: Calendar) -> String {
        deadlineText(deadline, state: DeadlineState(deadline: deadline, now: now, calendar: calendar), now: now, calendar: calendar)
    }

    private static func deadlineText(_ deadline: ResolvedDate, state: DeadlineState?, now: Date, calendar: Calendar) -> String {
        switch state ?? DeadlineState(deadline: deadline, now: now, calendar: calendar) {
        case .ahead(let days):
            return "due " + dayText(deadline.date, days: days, now: now, calendar: calendar, abbreviated: true)
        case .dueToday:
            return deadline.hasTime ? "due " + timeText(deadline.date, calendar: calendar) : "due today"
        case .missed(0):
            return "was due " + timeText(deadline.date, calendar: calendar)
        case .missed(let days):
            // A weekday reads as this past one only inside the last six days. Further back
            // the day and month say enough: the red box counts the days, so a year would
            // only push the text past the column.
            let day = days < 7 ? weekday(deadline.date, calendar: calendar)
                : formatter(template: "dMMM", calendar: calendar).string(from: deadline.date)
            return "was due " + day
        }
    }

    /// What a task has, as the date popover says it on top: `Do today`, `Due Fri`,
    /// `Do Mon · due Fri`, `Was due Sat`, or `No date`.
    ///
    /// Unlike the column it has room, so tomorrow is `tomorrow` rather than a weekday and a
    /// time follows its day (`Do Fri at 3 PM`).
    static func sentence(day: ResolvedDate?, deadline: ResolvedDate?, now: Date, calendar: Calendar) -> String {
        var parts: [String] = []
        if let day { parts.append("do " + sentenceDay(day, now: now, calendar: calendar)) }
        if let deadline {
            let missed = DeadlineState(deadline: deadline, now: now, calendar: calendar).isMissed
            parts.append((missed ? "was due " : "due ") + sentenceDay(deadline, now: now, calendar: calendar))
        }
        guard let first = parts.first?.first else { return "No date" }
        let text = parts.joined(separator: " · ")
        return first.uppercased() + text.dropFirst()
    }

    /// `today`, `tomorrow`, `yesterday`, a weekday within six days either way, else a date;
    /// then `at 3 PM` when it names a time.
    private static func sentenceDay(_ resolved: ResolvedDate, now: Date, calendar: Calendar) -> String {
        let days = dayDelta(from: now, to: resolved.date, calendar: calendar)
        let day: String = switch days {
        case 0: "today"
        case 1: "tomorrow"
        case -1: "yesterday"
        case -6...6: weekday(resolved.date, calendar: calendar)
        default: dayText(resolved.date, days: days, now: now, calendar: calendar, abbreviated: true)
        }
        guard resolved.hasTime else { return day }
        return "\(day) at \(timeText(resolved.date, calendar: calendar))"
    }

    // MARK: - Internals

    /// The day half of the column.
    ///
    /// Weekday names are only used inside 2...6 days: at exactly 7 the weekday repeats
    /// today's, which would read as "this coming Tuesday" for a task a week out.
    private static func dayText(
        _ date: Date,
        days: Int,
        now: Date,
        calendar: Calendar,
        abbreviated: Bool
    ) -> String {
        switch days {
        case 0:
            return "Today"
        case 1:
            return abbreviated ? weekday(date, calendar: calendar) : "Tomorrow"
        case 2...6:
            return weekday(date, calendar: calendar)
        default:
            // Everything else, including a date in the past that has not been rolled yet.
            let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
            let template = sameYear ? "dMMM" : "dMMMyy"
            return formatter(template: template, calendar: calendar).string(from: date)
        }
    }

    private static func weekday(_ date: Date, calendar: Calendar) -> String {
        formatter(template: "EEE", calendar: calendar).string(from: date)
    }

    /// `3 PM` on the hour, `3:30 PM` otherwise - but only where the locale writes a
    /// meridiem.
    ///
    /// Dropping `:00` is only safe when something is left that still reads as a time.
    /// In a 24-hour locale it is not: 15:00 becomes `15`, which in a column that
    /// otherwise holds `Oct 15` reads as a day of the month, and `Wed 18:00` becomes
    /// `Wed 18`, which reads as a date outright. So the minutes are dropped only when
    /// the locale's own short time format carries an AM/PM marker.
    private static func timeText(_ date: Date, calendar: Calendar) -> String {
        let onTheHour = calendar.component(.minute, from: date) == 0
        let template = onTheHour && usesMeridiem(calendar: calendar) ? "j" : "jmm"
        return formatter(template: template, calendar: calendar).string(from: date)
    }

    /// `true` when this locale writes times with an AM/PM marker.
    ///
    /// Asked of the resolved pattern rather than of the locale's name, because it is a
    /// per-locale preference the user can also change in System Settings.
    private static func usesMeridiem(calendar: Calendar) -> Bool {
        let locale = calendar.locale ?? .autoupdatingCurrent
        let key = locale.identifier
        if let cached = meridiemByLocale[key] { return cached }

        let pattern = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: locale) ?? ""
        let result = pattern.contains("a") || pattern.contains("b") || pattern.contains("B")
        meridiemByLocale[key] = result
        return result
    }

    private static var meridiemByLocale: [String: Bool] = [:]

    /// Whole calendar days between two days, through `Calendar` and never through
    /// arithmetic on seconds.
    private static func dayDelta(from: Date, to: Date, calendar: Calendar) -> Int {
        let start = calendar.startOfDay(for: from)
        let end = calendar.startOfDay(for: to)
        return calendar.dateComponents([.day], from: start, to: end).day ?? 0
    }

    /// `DateFormatter` is an order of magnitude cheaper than building a `FormatStyle` per
    /// call, and a row formats its date on every frame of a drag, so they are cached by
    /// template, time zone and locale. Main-actor isolated, like everything that draws.
    private static var formatters: [String: DateFormatter] = [:]

    private static func formatter(template: String, calendar: Calendar) -> DateFormatter {
        let locale = calendar.locale ?? .autoupdatingCurrent
        let key = "\(template)|\(calendar.timeZone.identifier)|\(locale.identifier)"
        if let cached = formatters[key] { return cached }

        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate(template)
        formatters[key] = formatter
        return formatter
    }
}
