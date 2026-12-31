//! 桌面端摄像头采集：Windows Media Foundation 与 Linux V4L2 由 `nokhwa` 绑定系统设备，
//! 帧解码为 RGBA 后交给引擎做 VP8 编码。Android 端由系统 Camera2 桥接把帧送入同一入口。

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

#[cfg(any(target_os = "windows", target_os = "linux"))]
pub fn start_capture(
    handle: i64,
    user_id: i64,
    stop: Arc<AtomicBool>,
) -> Result<(), String> {
    use nokhwa::pixel_format::RgbAFormat;
    use nokhwa::utils::{
        CameraFormat, CameraIndex, FrameFormat, RequestedFormat, RequestedFormatType, Resolution,
    };
    use nokhwa::Camera;

    let (ready_tx, ready_rx) = std::sync::mpsc::sync_channel::<Result<(), String>>(1);
    std::thread::Builder::new()
        .name("nagigram-camera".into())
        .spawn(move || {
            let requested = RequestedFormat::new::<RgbAFormat>(RequestedFormatType::Closest(
                CameraFormat::new(Resolution::new(320, 240), FrameFormat::YUYV, 15),
            ));
            let mut camera = match Camera::new(CameraIndex::Index(0), requested) {
                Ok(c) => c,
                Err(e) => {
                    let _ = ready_tx.send(Err(format!("打开摄像头失败：{e}")));
                    return;
                }
            };
            if let Err(e) = camera.open_stream() {
                let _ = ready_tx.send(Err(format!("启动摄像头失败：{e}")));
                return;
            }
            let _ = ready_tx.send(Ok(()));
            while !stop.load(Ordering::Relaxed) {
                match camera.frame() {
                    Ok(buffer) => {
                        let res = buffer.resolution();
                        match buffer.decode_image::<RgbAFormat>() {
                            Ok(image) => {
                                crate::calls::engine::push_camera_frame(
                                    handle,
                                    user_id,
                                    res.width_x,
                                    res.height_y,
                                    image.as_raw(),
                                );
                            }
                            Err(e) => eprintln!("摄像头帧解码失败：{e}"),
                        }
                    }
                    Err(e) => {
                        eprintln!("读取摄像头帧失败：{e}");
                        std::thread::sleep(Duration::from_millis(100));
                    }
                }
            }
            camera.stop_stream();
        })
        .map_err(|e| format!("启动摄像头线程失败：{e}"))?;
    match ready_rx.recv_timeout(Duration::from_secs(6)) {
        Ok(Ok(())) => Ok(()),
        Ok(Err(e)) => Err(e),
        Err(_) => Err("打开摄像头超时".to_string()),
    }
}

/// Android 端没有 Rust 摄像头后端，由 Kotlin Camera2 系统桥接通过 FFI 推帧。
#[cfg(target_os = "android")]
pub fn start_capture(
    _handle: i64,
    _user_id: i64,
    _stop: Arc<AtomicBool>,
) -> Result<(), String> {
    Ok(())
}
