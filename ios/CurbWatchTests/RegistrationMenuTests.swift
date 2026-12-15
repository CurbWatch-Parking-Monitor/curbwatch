import Testing
import UIKit
@testable import CurbWatch

@MainActor @Suite struct RegistrationMenuTests {
    @Test func stateAndLicenseMenusStayAttachedDuringUpdates() throws {
        for (choices, initial, next) in [(RegistrationMenu.states, "NY", "CA"),
                                         (RegistrationMenu.licenses, "PAS", "COM")] {
            var chosen: String?
            let view = RegistrationMenu(label: "Test", selection: initial, options: choices) { chosen = $0 }
            let coordinator = view.makeCoordinator()
            let button = UIButton()
            view.configure(button, coordinator: coordinator)
            let menu = try #require(button.menu)
            #expect(menu.children.count == choices.count)
            let actions = menu.children.compactMap { $0 as? UIAction }
            let index = try #require(choices.firstIndex { $0.code == next })
            #expect(actions.filter { $0.state == .on }.map(\.title) == choices.filter { $0.code == initial }.map(\.title))

            // The button must keep the same open menu (and scroll position)
            // even when SwiftUI supplies a new view and action closure.
            let updated = RegistrationMenu(label: "Test", selection: initial, options: choices) { chosen = "new-" + $0 }
            updated.configure(button, coordinator: coordinator)
            #expect(button.menu === menu)
            button.sendAction(actions[index])
            #expect(chosen == "new-" + next)
            let changed = RegistrationMenu(label: "Test", selection: next, options: choices) { _ in }
            changed.configure(button, coordinator: coordinator)
            let current = try #require(button.menu)
            #expect(current.children.compactMap { $0 as? UIAction }.filter { $0.state == .on }.map(\.title) == [choices[index].title])
            #expect(button.accessibilityValue == choices[index].title)
        }
    }
}
