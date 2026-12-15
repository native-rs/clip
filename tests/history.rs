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

#[test]
fn distinguishes_ambiguous_drop_names_from_explicit_folders_without_disk_access() {
    fn drop_list(body: &str, wide: bool) -> Payload {
        let mut bytes = vec![0; 20];
        bytes[0] = 20;
        bytes[16] = u8::from(wide);
        if wide {
            bytes.extend(body.encode_utf16().flat_map(u16::to_le_bytes));
        } else {
            bytes.extend(body.as_bytes());
        }
        Payload(vec![Format {
            kind: Kind::Files,
            bytes,
        }])
    }
    for wide in [false, true] {
        assert_eq!(drop_list("c:/path/\0\0", wide).file_flags(), (false, true));
        assert_eq!(
            drop_list("c:/path/\0d:/a\0\0", wide).file_flags(),
            (true, false)
        );
        assert_eq!(
            drop_list("c:/foo и ещё 2\0\0", wide).file_flags(),
            (false, false)
        );
        assert_eq!(drop_list("\0\0", wide).file_flags(), (false, false));
    }
    let malformed = Payload(vec![Format {
        kind: Kind::Files,
        bytes: vec![0xff; 20],
    }]);
    assert_eq!(malformed.file_flags(), (false, false));
    assert_eq!(text("not a file").file_flags(), (false, false));
}
