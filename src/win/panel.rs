use crate::desktop::{SendAction, Updates};
use serde::Deserialize;
use serde_json::{Value, json};
use std::sync::mpsc::{self, Receiver};
#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Setting {
    WinV,
    Startup,
    Pause,
    Clear,
    Exit,
}

#[derive(Deserialize)]
#[serde(tag = "action", rename_all = "snake_case")]
pub enum Command {
    Copy { id: u64 },
    Paste { id: u64 },
    Capture,
    Remove { id: u64 },
    UndoRemove,
    TogglePin { id: u64 },
    EntryMenu { id: u64, x: i32, y: i32 },
    Settings,
    Update,
    ChangeSetting { setting: Setting },
    Close,
    Drag,
    Search { query: String },
    Filter { view: String },
    Previews { ids: Vec<u64> },
}

pub struct Panel {
    events: async_channel::Sender<Value>,
    inbox: Receiver<Command>,
}
impl Panel {
    pub fn new(target: usize) -> (Self, SendAction, Updates) {
        let (events, updates) = async_channel::unbounded();
        let (tx, inbox) = mpsc::channel();
        let send = Box::new(move |value| {
            if let Ok(command) = serde_json::from_value::<Command>(value) {
                if tx.send(command).is_ok() {
                    unsafe {
                        super::PostMessageW(target as _, super::UI_COMMAND, 0, 0);
                    }
                }
            }
        });
        (Self { events, inbox }, send, updates)
    }
    pub fn command(&self) -> Option<Command> {
        self.inbox.try_recv().ok()
    }
    pub fn send(&self, method: &str, data: &impl serde::Serialize) {
        let _ = self.events.try_send(json!({"method":method,"data":data}));
    }
}
