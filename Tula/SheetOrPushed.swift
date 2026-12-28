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
