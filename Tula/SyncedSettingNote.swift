import SwiftUI

/// Footer line under a group of settings that sync, shown only while sync is on.
struct SyncedSettingNote: View {
    var subject: String? = nil

    var body: some View {
        if CloudSyncCenter.shared.isEnabled {
            Text(subject.map { "\($0) applies to all your phones." } ?? "Applies to all your phones.")
                .font(.tula(.footnote))
        }
    }
}
