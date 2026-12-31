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

/// 解析 Android Camera2 桥接打包的原始 YUV_420_888 帧并交给引擎。
/// 负载前 40 字节为 10 个小端 u32：rotation、y_row、y_pix、u_row、u_pix、v_row、v_pix、y_len、u_len、v_len，
/// 其后依次是 Y、U、V 三个平面的原始字节；颜色转换与旋转全部在 Rust 内完成。
pub fn push_android_yuv_frame(
    handle: i64,
    user_id: i64,
    width: u32,
    height: u32,
    payload: &[u8],
) -> Result<(), String> {
    const HEADER: usize = 40;
    if width == 0 || height == 0 {
        return Err("无效的画面尺寸".to_string());
    }
    if payload.len() < HEADER {
        return Err("YUV 帧头不完整".to_string());
    }
    let field = |i: usize| -> usize {
        u32::from_le_bytes([payload[i * 4], payload[i * 4 + 1], payload[i * 4 + 2], payload[i * 4 + 3]]) as usize
    };
    let rotation = field(0) as u32;
    let y_row = field(1);
    let y_pix = field(2);
    let u_row = field(3);
    let u_pix = field(4);
    let v_row = field(5);
    let v_pix = field(6);
    let y_len = field(7);
    let u_len = field(8);
    let v_len = field(9);
    let mut off = HEADER;
    let y_end = off.checked_add(y_len).ok_or_else(|| "Y 平面长度溢出".to_string())?;
    let y_plane = payload.get(off..y_end).ok_or_else(|| "Y 平面数据不完整".to_string())?;
    off = y_end;
    let u_end = off.checked_add(u_len).ok_or_else(|| "U 平面长度溢出".to_string())?;
    let u_plane = payload.get(off..u_end).ok_or_else(|| "U 平面数据不完整".to_string())?;
    off = u_end;
    let v_end = off.checked_add(v_len).ok_or_else(|| "V 平面长度溢出".to_string())?;
    let v_plane = payload.get(off..v_end).ok_or_else(|| "V 平面数据不完整".to_string())?;
    let (out_w, out_h, rgba) = crate::calls::video::yuv420_to_rgba_rotated(
        width, height, rotation, y_plane, y_row, y_pix, u_plane, u_row, u_pix, v_plane, v_row, v_pix,
    )?;
    crate::calls::engine::push_camera_frame(handle, user_id, out_w, out_h, &rgba);
    Ok(())
}
