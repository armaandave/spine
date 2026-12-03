import SwiftUI

extension EnvironmentValues {
    /// The AI chat's repository while AI is on in Settings; nil hides every Spine button outside the tab bar.
    @Entry var askSpineRepository: AIRepository? = nil
}
