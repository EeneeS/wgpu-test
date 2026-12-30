use winit::event_loop::{ControlFlow, EventLoop} ;
use app::App;

mod app;
mod render_engine;
mod mesh;

fn main() {
    let event_loop = EventLoop::new().unwrap();
    event_loop.set_control_flow(ControlFlow::Poll);
    // event_loop.set_control_flow(ControlFlow::Wait);

    let mut app = App::default();
    let _ = event_loop.run_app(&mut app);
}
