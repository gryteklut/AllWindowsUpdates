#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

fn main() {
    updatedock_lib::prepare_desktop_process();
    updatedock_lib::run()
}
