//! Keyboard routing for the local Clip menu. No history or clipboard IO.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) enum MoreItem {
    Text,
    Queue,
    Pause,
    Clear,
    Preferences,
}

impl MoreItem {
    pub(crate) const ITEMS: [Self; 5] = [
        Self::Text,
        Self::Queue,
        Self::Pause,
        Self::Clear,
        Self::Preferences,
    ];

    pub(crate) const fn first() -> Self {
        Self::Text
    }

    pub(crate) const fn last() -> Self {
        Self::Preferences
    }

    fn step(self, reverse: bool) -> Self {
        let i = Self::ITEMS.iter().position(|&item| item == self).unwrap();
        Self::ITEMS[(i + if reverse { Self::ITEMS.len() - 1 } else { 1 }) % Self::ITEMS.len()]
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) enum MenuKey {
    Highlight(MoreItem),
    Activate(MoreItem),
    Dismiss,
    FocusSearch,
    Consume,
}

/// Every event while the popup is open stays out of Clip's normal row
/// shortcuts. In particular Enter can never fall through to copy/paste.
pub(crate) fn menu_key(
    current: Option<MoreItem>,
    key: &str,
    modified: bool,
    held: bool,
) -> MenuKey {
    use MenuKey::*;
    if modified {
        return Consume;
    }
    match key {
        "up" => Highlight(current.map_or_else(MoreItem::last, |item| item.step(true))),
        "down" => Highlight(current.map_or_else(MoreItem::first, |item| item.step(false))),
        "home" => Highlight(MoreItem::first()),
        "end" => Highlight(MoreItem::last()),
        "enter" | "space" if !held => Activate(current.unwrap_or_else(MoreItem::first)),
        "escape" => Dismiss,
        "tab" => FocusSearch,
        _ => Consume,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use MenuKey::*;

    #[test]
    fn arrows_wrap_and_boundaries_are_explicit() {
        assert_eq!(
            menu_key(None, "up", false, false),
            Highlight(MoreItem::last())
        );
        assert_eq!(
            menu_key(None, "down", false, false),
            Highlight(MoreItem::first())
        );
        assert_eq!(
            menu_key(Some(MoreItem::Text), "up", false, false),
            Highlight(MoreItem::Preferences)
        );
        assert_eq!(
            menu_key(Some(MoreItem::Preferences), "down", false, false),
            Highlight(MoreItem::Text)
        );
        assert_eq!(
            menu_key(Some(MoreItem::Pause), "home", false, false),
            Highlight(MoreItem::Text)
        );
        assert_eq!(
            menu_key(Some(MoreItem::Pause), "end", false, false),
            Highlight(MoreItem::Preferences)
        );
    }

    #[test]
    fn activation_targets_only_the_menu_and_never_repeats() {
        assert_eq!(
            menu_key(Some(MoreItem::Queue), "enter", false, false),
            Activate(MoreItem::Queue)
        );
        assert_eq!(
            menu_key(Some(MoreItem::Clear), "space", false, false),
            Activate(MoreItem::Clear)
        );
        assert_eq!(
            menu_key(None, "enter", false, false),
            Activate(MoreItem::Text)
        );
        for key in ["enter", "space"] {
            assert_eq!(menu_key(Some(MoreItem::Pause), key, false, true), Consume);
            assert_eq!(menu_key(Some(MoreItem::Pause), key, true, false), Consume);
        }
        for key in ["delete", "z", "a", "f"] {
            assert_eq!(menu_key(None, key, false, false), Consume);
        }
    }

    #[test]
    fn escape_and_tab_leave_the_popup_without_selecting_anything() {
        assert_eq!(
            menu_key(Some(MoreItem::Clear), "escape", false, false),
            Dismiss
        );
        assert_eq!(
            menu_key(Some(MoreItem::Clear), "tab", false, false),
            FocusSearch
        );
    }
}
