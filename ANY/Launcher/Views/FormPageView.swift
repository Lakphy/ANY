import SwiftUI

/// Renders a `FormDataSource` inside the launcher's glass surface.
struct FormPageView: View {
    let source: any FormDataSource

    var body: some View {
        SettingsForm {
            source.makeContent()
        }
    }
}
