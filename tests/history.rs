use rust_clipboard::{Format, History, Kind, Payload};

fn text(value: &str) -> Payload {
    Payload(vec![Format {
        kind: Kind::Text,
        bytes: value
            .encode_utf16()
            .chain([0])
            .flat_map(u16::to_le_bytes)
            .collect(),
    }])
}

#[test]
fn finds_russian_text_and_moves_duplicates_to_the_top() {
    let mut history = History::default();
    let first = history.record(text("Привет, Windows!"));
    history.record(text("Другой текст"));
    assert_eq!(history.record(text("Привет, Windows!")), first);
    assert_eq!(history.entries.len(), 2);
    assert_eq!(history.entries[0].id, first);
    assert_eq!(history.matches("ПРИВЕТ").count(), 1);
}

#[test]
fn clear_preserves_pinned_items() {
    let mut history = History::default();
    let keep = history.record(text("keep"));
    history.toggle_pin(keep);
    history.record(text("discard"));
    history.clear_unpinned();
    assert_eq!(history.entries.len(), 1);
    assert_eq!(history.entries[0].id, keep);
}

#[test]
fn deleting_an_item_removes_it_from_search() {
    let mut history = History::default();
    let id = history.record(text("удалить"));
    history.remove(id);
    assert_eq!(history.matches("удалить").count(), 0);
}

#[test]
fn finds_all_files_in_a_unicode_drop_list() {
    let mut buffer = vec![20, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0];
    let paths = ["C:\\Users\\Test\\Фото.png", "D:\\Музыка\\Плейлист.m3u"];
    for path in paths {
        buffer.extend(path.encode_utf16().chain([0]).flat_map(u16::to_le_bytes));
    }
    buffer.extend([0, 0]);
    let payload = Payload(vec![Format {
        kind: Kind::Files,
        bytes: buffer,
    }]);
    assert_eq!(payload.files(), paths);
    assert_eq!(payload.label(), "Фото.png и ещё 1");
    let mut history = History::default();
    history.record(payload);
    assert_eq!(history.matches("ПЛЕЙЛИСТ").count(), 1);
}
