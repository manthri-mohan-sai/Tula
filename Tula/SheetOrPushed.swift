import SwiftUI

/// A form's container: its own stack when presented as a sheet, none when pushed onto a host
/// sheet's stack, so a second step never opens as a sheet on a sheet. The form's Cancel
/// replaces Back when pushed.
struct SheetOrPushed<Content: View>: View {
    let pushed: Bool
    @ViewBuilder let content: Content

    var body: some View {
        if pushed {
            content.navigationBarBackButtonHidden(true)
        } else {
            NavigationStack { content }
        }
    }
}

/// A screen's container: its own stack when it opens as a sheet, none when pushed onto another stack (such as
/// Settings), where the system back button replaces its Done.
struct StackUnlessPushed<Content: View>: View {
    let pushed: Bool
    @ViewBuilder let content: Content

    var body: some View {
        if pushed {
            content
        } else {
            NavigationStack { content }
        }
    }
}
