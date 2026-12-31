//! 纯 Rust VP8 编解码：本地画面转 I420 后编码，远端 VP8 帧解码并转 RGBA（供界面显示）。

use bytes::Bytes;
use vp8_decoder::{DecodeError, Decoder as Vp8Decoder};
use vp8_encoder::{Encoder as Vp8Encoder, EncoderConfig, Picture};

pub const VIDEO_WIDTH: u32 = 320;
pub const VIDEO_HEIGHT: u32 = 240;

pub struct VideoEncoder {
    encoder: Vp8Encoder,
    width: u32,
    height: u32,
    i420: Vec<u8>,
}

impl VideoEncoder {
    pub fn new(width: u32, height: u32) -> Result<Self, String> {
        let width = width & !1;
        let height = height & !1;
        let encoder = Vp8Encoder::new(
            EncoderConfig::new(width, height, 15, 500_000).with_keyframe_interval(Some(30)),
        )
            .map_err(|e| format!("创建 VP8 编码器失败：{e:?}"))?;
        Ok(Self {
            encoder,
            width,
            height,
            i420: vec![0u8; (width * height * 3 / 2) as usize],
        })
    }

    /// 输入 RGBA 画面（宽高必须与编码器一致），返回一帧原始 VP8 数据。
    pub fn encode_rgba(&mut self, rgba: &[u8]) -> Option<Bytes> {
        let w = self.width as usize;
        let h = self.height as usize;
        if rgba.len() < w * h * 4 {
            return None;
        }
        rgba_to_i420(rgba, &mut self.i420, self.width, self.height);
        let picture = Picture::from_i420(&self.i420, self.width, self.height)?;
        match self.encoder.encode(&picture, false) {
            Ok(Some(frame)) => Some(Bytes::from(frame.data)),
            _ => None,
        }
    }

    pub fn encode_i420(&mut self, i420: &[u8]) -> Option<Bytes> {
        let picture = Picture::from_i420(i420, self.width, self.height)?;
        match self.encoder.encode(&picture, false) {
            Ok(Some(frame)) => Some(Bytes::from(frame.data)),
            _ => None,
        }
    }

    pub fn request_keyframe(&mut self) {
        self.encoder.request_keyframe();
    }
}

pub struct VideoDecoder {
    decoder: Vp8Decoder,
}

impl VideoDecoder {
    pub fn new() -> Self {
        Self {
            decoder: Vp8Decoder::new(),
        }
    }

    /// 解码一帧 VP8，返回 (原始宽, 原始高, RGBA)；需要关键帧或解码失败时返回 None。
    pub fn decode_rgba(&mut self, frame: &[u8]) -> Option<(u32, u32, Vec<u8>)> {
        match self.decoder.decode(frame) {
            Ok(Some(pic)) => {
                let i420 = pic.to_i420();
                let mut rgba = vec![0u8; (pic.width * pic.height * 4) as usize];
                i420_to_rgba(&i420, &mut rgba, pic.width, pic.height);
                Some((pic.width, pic.height, rgba))
            }
            Ok(None) => None,
            Err(DecodeError::NeedKeyframe) => None,
            Err(_) => None,
        }
    }
}

pub fn rgba_to_i420(rgba: &[u8], out: &mut [u8], width: u32, height: u32) {
    let w = width as usize;
    let h = height as usize;
    let y_size = w * h;
    let cw = (w + 1) / 2;
    let ch = (h + 1) / 2;
    out[..y_size].fill(0);
    out[y_size..y_size + cw * ch].fill(128);
    out[y_size + cw * ch..y_size + cw * ch * 2].fill(128);
    for row in 0..h {
        for col in 0..w {
            let i = (row * w + col) * 4;
            let r = rgba[i] as i32;
            let g = rgba[i + 1] as i32;
            let b = rgba[i + 2] as i32;
            let y = ((66 * r + 129 * g + 25 * b + 128) >> 8) + 16;
            out[row * w + col] = y.clamp(0, 255) as u8;
            if row % 2 == 0 && col % 2 == 0 {
                let u = ((-38 * r - 74 * g + 112 * b + 128) >> 8) + 128;
                let v = ((112 * r - 94 * g - 18 * b + 128) >> 8) + 128;
                let ci = (row / 2) * cw + col / 2;
                out[y_size + ci] = u.clamp(0, 255) as u8;
                out[y_size + cw * ch + ci] = v.clamp(0, 255) as u8;
            }
        }
    }
}

pub fn i420_to_rgba(i420: &[u8], out: &mut [u8], width: u32, height: u32) {
    let w = width as usize;
    let h = height as usize;
    let y_size = w * h;
    let cw = (w + 1) / 2;
    let ch = (h + 1) / 2;
    for row in 0..h {
        for col in 0..w {
            let y = i420[row * w + col] as i32;
            let ci = (row / 2) * cw + col / 2;
            let u = i420[y_size + ci] as i32 - 128;
            let v = i420[y_size + cw * ch + ci] as i32 - 128;
            let r = (y - 16) * 298 + v * 409;
            let g = (y - 16) * 298 - u * 100 - v * 208;
            let b = (y - 16) * 298 + u * 516;
            let o = (row * w + col) * 4;
            out[o] = ((r + 128) >> 8).clamp(0, 255) as u8;
            out[o + 1] = ((g + 128) >> 8).clamp(0, 255) as u8;
            out[o + 2] = ((b + 128) >> 8).clamp(0, 255) as u8;
            out[o + 3] = 255;
        }
    }
}


/// 把 Android Camera2 的 YUV_420_888 原始平面转换为 RGBA，并按顺时针方向旋转 0/90/180/270 度。
/// 支持带行/像素步长的平面数据，所有颜色转换与旋转均在 Rust 完成。
#[allow(clippy::too_many_arguments)]
pub fn yuv420_to_rgba_rotated(
    width: u32,
    height: u32,
    rotation: u32,
    y_plane: &[u8],
    y_row_stride: usize,
    y_pixel_stride: usize,
    u_plane: &[u8],
    u_row_stride: usize,
    u_pixel_stride: usize,
    v_plane: &[u8],
    v_row_stride: usize,
    v_pixel_stride: usize,
) -> Result<(u32, u32, Vec<u8>), String> {
    if width == 0 || height == 0 || width > 4096 || height > 4096 {
        return Err("无效的 YUV 画面尺寸".to_string());
    }
    if !matches!(rotation, 0 | 90 | 180 | 270) {
        return Err("无效的旋转角度".to_string());
    }
    let sw = width as usize;
    let sh = height as usize;
    let (out_w, out_h) = if rotation == 90 || rotation == 270 {
        (sh, sw)
    } else {
        (sw, sh)
    };
    let mut out = vec![0u8; out_w * out_h * 4];
    for sy in 0..sh {
        let y_row = sy * y_row_stride;
        let u_row = (sy / 2) * u_row_stride;
        let v_row = (sy / 2) * v_row_stride;
        for sx in 0..sw {
            let y_idx = y_row + sx * y_pixel_stride;
            let y = *y_plane.get(y_idx).ok_or_else(|| "Y 平面数据长度不足".to_string())? as i32;
            let u_idx = u_row + (sx / 2) * u_pixel_stride;
            let v_idx = v_row + (sx / 2) * v_pixel_stride;
            let u = *u_plane.get(u_idx).ok_or_else(|| "U 平面数据长度不足".to_string())? as i32 - 128;
            let v = *v_plane.get(v_idx).ok_or_else(|| "V 平面数据长度不足".to_string())? as i32 - 128;
            let r = (y + ((1436 * v) >> 10)).clamp(0, 255) as u8;
            let g = (y - ((352 * u + 731 * v) >> 10)).clamp(0, 255) as u8;
            let b = (y + ((1815 * u) >> 10)).clamp(0, 255) as u8;
            let (dx, dy) = match rotation {
                0 => (sx, sy),
                90 => (sh - 1 - sy, sx),
                180 => (sw - 1 - sx, sh - 1 - sy),
                _ => (sy, sw - 1 - sx),
            };
            let oi = (dy * out_w + dx) * 4;
            out[oi] = r;
            out[oi + 1] = g;
            out[oi + 2] = b;
            out[oi + 3] = 255;
        }
    }
    Ok((out_w as u32, out_h as u32, out))
}

/// 把 RGBA 画面最近邻缩放到目标尺寸（界面显示用的缩略预览）。
pub fn scale_rgba(src: &[u8], sw: u32, sh: u32, dw: u32, dh: u32) -> Vec<u8> {
    let mut out = vec![0u8; (dw * dh * 4) as usize];
    if sw == 0 || sh == 0 || dw == 0 || dh == 0 {
        return out;
    }
    for y in 0..dh {
        let sy = (y as u64 * sh as u64 / dh as u64) as u32;
        for x in 0..dw {
            let sx = (x as u64 * sw as u64 / dw as u64) as u32;
            let si = ((sy * sw + sx) * 4) as usize;
            let di = ((y * dw + x) * 4) as usize;
            if si + 3 < src.len() && di + 3 < out.len() {
                out[di..di + 4].copy_from_slice(&src[si..si + 4]);
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn vp8_encode_decode_roundtrip() {
        let mut enc = VideoEncoder::new(160, 120).unwrap();
        let mut rgba = vec![0u8; 160 * 120 * 4];
        for i in 0..(160 * 120) {
            rgba[i * 4] = (i % 251) as u8;
            rgba[i * 4 + 1] = ((i / 160) % 256) as u8;
            rgba[i * 4 + 2] = 100;
            rgba[i * 4 + 3] = 255;
        }
        let frame = enc.encode_rgba(&rgba).expect("应产出 VP8 关键帧");
        let mut dec = VideoDecoder::new();
        let (w, h, out) = dec.decode_rgba(&frame).expect("应能解码自己的 VP8 帧");
        assert_eq!((w, h), (160, 120));
        assert_eq!(out.len(), 160 * 120 * 4);
        assert!(out.iter().any(|b| *b != 0));
    }

    #[test]
    fn yuv420_rotation_matches_clockwise() {
        let (w, h, out) = yuv420_to_rgba_rotated(
            2, 2, 90,
            &[10, 20, 30, 40], 2, 1,
            &[128], 2, 1,
            &[128], 2, 1,
        )
        .unwrap();
        assert_eq!((w, h), (2, 2));
        let lum = |i: usize| out[i * 4];
        assert_eq!([lum(0), lum(1), lum(2), lum(3)], [30, 10, 40, 20]);
        let (_, _, flat) = yuv420_to_rgba_rotated(
            2, 2, 0, &[10, 20, 30, 40], 2, 1, &[128], 2, 1, &[128], 2, 1,
        )
        .unwrap();
        let lum0 = |i: usize| flat[i * 4];
        assert_eq!([lum0(0), lum0(1), lum0(2), lum0(3)], [10, 20, 30, 40]);
    }
}
