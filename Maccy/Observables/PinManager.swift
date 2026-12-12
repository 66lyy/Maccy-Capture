import Defaults
import Observation
import SwiftUI

nonisolated struct PinOrder: Codable, Equatable, Defaults.Serializable {
  var pins: [String]

  init(pins: [String] = []) {
    self.pins = Self.uniquePins(pins)
  }

  mutating func reconcile(with assignedPins: [String]) {
    let assignedPins = Self.uniquePins(assignedPins)
    let assignedPinSet = Set(assignedPins)
    pins = Self.uniquePins(pins).filter { assignedPinSet.contains($0) }

    for pin in assignedPins where !pins.contains(pin) {
      pins.append(pin)
    }
  }

  mutating func append(_ pin: String) {
    guard !pin.isEmpty, !pins.contains(pin) else { return }
    pins.append(pin)
  }

  mutating func remove(_ pin: String) {
    pins.removeAll { $0 == pin }
  }

  func ordered<Item>(_ items: [Item], by pin: (Item) -> String?) -> [Item] {
    guard !pins.isEmpty else { return items }
    var groups = Dictionary(grouping: items, by: pin)
    var ordered = pins.flatMap { groups.removeValue(forKey: $0) ?? [] }
    if !groups.isEmpty { ordered += items.filter { groups[pin($0)] != nil } }
    return ordered
  }

  private static func uniquePins(_ pins: [String]) -> [String] {
    var uniquePins: [String] = []
    for pin in pins where !pin.isEmpty && !uniquePins.contains(pin) {
      uniquePins.append(pin)
    }
    return uniquePins
  }
}

@Observable
final class PinManager {
  private(set) var pinnedItems: [HistoryItemDecorator] = []

  var availablePins: [String] {
    let assignedPins = Set(pinnedItems.compactMap(\.item.pin))
    return HistoryItem.sortedPins(HistoryItem.supportedPins.subtracting(assignedPins))
  }

  func load(from items: [HistoryItemDecorator]) {
    pinnedItems = items.filter(\.isPinned)
    reconcileOrder()
    sortPinnedItems()
  }

  func toggle(_ item: HistoryItemDecorator) {
    if item.isPinned {
      unpin(item)
    } else {
      pin(item)
    }
  }

  func add(_ item: HistoryItemDecorator) {
    guard item.isPinned, !pinnedItems.contains(item) else { return }
    pinnedItems.append(item)
    reconcileOrder()
    sortPinnedItems()
  }

  func replace(_ oldItem: HistoryItemDecorator, with newItem: HistoryItemDecorator) {
    guard newItem.isPinned else { return }
    guard let index = pinnedItems.firstIndex(of: oldItem) else {
      add(newItem)
      return
    }
    pinnedItems[index] = newItem
  }

  func didUpdatePin(of item: HistoryItemDecorator, from oldPin: String?) {
    guard let pin = item.item.pin, pin != oldPin else { return }
    if !pinnedItems.contains(item) {
      pinnedItems.append(item)
    }

    Defaults[.pinOrder] = PinOrder(pins: pinnedItems.compactMap(\.item.pin))
    sortPinnedItems()
  }

  func remove(_ item: HistoryItemDecorator, pin: String?) {
    guard let pin else { return }

    pinnedItems.removeAll { $0 == item }
    if !pinnedItems.contains(where: { $0.item.pin == pin }) {
      var order = Defaults[.pinOrder]
      order.remove(pin)
      Defaults[.pinOrder] = order
    }
  }

  func removeAll() {
    pinnedItems.removeAll()
    Defaults[.pinOrder] = PinOrder()
  }

  func move(from source: IndexSet, to destination: Int) {
    pinnedItems.moveElements(from: source, to: destination)
    Defaults[.pinOrder] = PinOrder(pins: pinnedItems.compactMap(\.item.pin))
  }

  private func pin(_ item: HistoryItemDecorator) {
    guard item.isUnpinned else { return }

    let pin = availablePins.randomElement() ?? ""
    item.item.pin = pin
    pinnedItems.append(item)

    var order = Defaults[.pinOrder]
    order.append(pin)
    Defaults[.pinOrder] = order
    sortPinnedItems()
  }

  private func unpin(_ item: HistoryItemDecorator) {
    guard let pin = item.item.pin else { return }

    item.item.pin = nil
    pinnedItems.removeAll { $0 == item }

    if !pinnedItems.contains(where: { $0.item.pin == pin }) {
      var order = Defaults[.pinOrder]
      order.remove(pin)
      Defaults[.pinOrder] = order
    }
  }

  private func reconcileOrder() {
    var order = Defaults[.pinOrder]
    order.reconcile(with: pinnedItems.compactMap(\.item.pin))
    Defaults[.pinOrder] = order
  }

  private func sortPinnedItems() {
    pinnedItems = Defaults[.pinOrder].ordered(pinnedItems) { $0.item.pin }
  }
}
