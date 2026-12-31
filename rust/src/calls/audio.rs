//! 三端音频输入输出：cpal 负责 Windows WASAPI · Linux ALSA · Android AAudio 系统桥接，
//! Opus 编解码由纯 Rust `rusty-opus` 完成。

use std::collections::VecDeque;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use bytes::Bytes;
use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use cpal::{FromSample, Sample, SampleFormat, SizedSample};
use rusty_opus::{Application, OpusDecoder, OpusEncoder};
use tokio::sync::mpsc::UnboundedSender;

const RATE: u32 = 48_000;
const FRAME_SAMPLES: usize = 960; // 20ms

pub fn probe_devices() -> Result<(), String> {
    let host = cpal::default_host();
    host.default_input_device()
        .ok_or_else(|| "未找到可用的麦克风".to_string())?;
    host.default_output_device()
        .ok_or_else(|| "未找到可用的扬声器".to_string())?;
    Ok(())
}

/// 启动音频采集与播放线程。Opus 编码后的 20ms 音频帧通过 `opus_tx` 发给 RTP 任务，
/// 对端解码后的 48kHz 双声道浮点 PCM 写入 `playback` 由播放回调消费。
pub fn spawn_audio_io(
    mute: Arc<AtomicBool>,
    opus_tx: UnboundedSender<Bytes>,
    playback: Arc<Mutex<VecDeque<f32>>>,
    stop: Arc<AtomicBool>,
) -> Result<(), String> {
    let (ready_tx, ready_rx) = std::sync::mpsc::sync_channel::<Result<(), String>>(1);
    std::thread::Builder::new()
        .name("nagigram-audio".into())
        .spawn(move || {
            match create_audio_streams(mute, opus_tx, playback) {
                Ok((input_stream, output_stream)) => {
                    let _ = ready_tx.send(Ok(()));
                    while !stop.load(Ordering::Relaxed) {
                        std::thread::sleep(Duration::from_millis(20));
                    }
                    drop(input_stream);
                    drop(output_stream);
                }
                Err(e) => {
                    let _ = ready_tx.send(Err(e));
                }
            }
        })
        .map_err(|e| format!("启动音频线程失败：{e}"))?;
    match ready_rx.recv_timeout(Duration::from_secs(5)) {
        Ok(Ok(())) => Ok(()),
        Ok(Err(e)) => Err(e),
        Err(_) => Err("启动音频设备超时".to_string()),
    }
}

fn create_audio_streams(
    mute: Arc<AtomicBool>,
    opus_tx: UnboundedSender<Bytes>,
    playback: Arc<Mutex<VecDeque<f32>>>,
) -> Result<(cpal::Stream, cpal::Stream), String> {
    let host = cpal::default_host();
    let input_device = host
        .default_input_device()
        .ok_or_else(|| "未找到可用的麦克风".to_string())?;
    let output_device = host
        .default_output_device()
        .ok_or_else(|| "未找到可用的扬声器".to_string())?;
    let input_config = input_device
        .default_input_config()
        .map_err(|e| format!("读取麦克风配置失败：{e}"))?;
    let output_config = output_device
        .default_output_config()
        .map_err(|e| format!("读取扬声器配置失败：{e}"))?;

    let input_stream = build_input_stream(&input_device, &input_config, mute, opus_tx)?;
    let output_stream = build_output_stream(&output_device, &output_config, playback)?;
    input_stream
        .play()
        .map_err(|e| format!("启动麦克风失败：{e}"))?;
    output_stream
        .play()
        .map_err(|e| format!("启动扬声器失败：{e}"))?;
    Ok((input_stream, output_stream))
}

fn build_input_stream(
    device: &cpal::Device,
    config: &cpal::SupportedStreamConfig,
    mute: Arc<AtomicBool>,
    opus_tx: UnboundedSender<Bytes>,
) -> Result<cpal::Stream, String> {
    let sample_format = config.sample_format();
    let stream_config: cpal::StreamConfig = config.clone().into();
    let src_rate = config.sample_rate();
    let channels = config.channels() as usize;
    let encoder = OpusEncoder::new(RATE as i32, 2, Application::Audio)
        .map_err(|e| format!("创建 Opus 编码器失败：{e}"))?;
    let state = std::sync::Arc::new(Mutex::new(CaptureState {
        encoder,
        resampler: MonoResampler::new(src_rate),
        pending: Vec::with_capacity(FRAME_SAMPLES * 2),
        stereo: vec![0.0f32; FRAME_SAMPLES * 2],
        packet: vec![0u8; 4000],
    }));
    let err_fn = |err| eprintln!("麦克风采集错误：{err}");
    macro_rules! build {
        ($t:ty) => {{
            let state = state.clone();
            let mute = mute.clone();
            let opus_tx = opus_tx.clone();
            device
                .build_input_stream::<$t, _, _>(
                    stream_config,
                    move |data: &[$t], _: &cpal::InputCallbackInfo| {
                        let mut st = match state.lock() {
                            Ok(g) => g,
                            Err(_) => return,
                        };
                        let mut mono = Vec::with_capacity(data.len() / channels.max(1));
                        for frame in data.chunks(channels.max(1)) {
                            let mut sum = 0.0f32;
                            for &s in frame {
                                sum += f32::from_sample(s);
                            }
                            mono.push(sum / frame.len() as f32);
                        }
                        st.push_capture(&mono, &mute, &opus_tx);
                    },
                    err_fn,
                    None,
                )
                .map_err(|e| format!("打开麦克风失败：{e}"))
        }};
    }
    match sample_format {
        SampleFormat::F32 => build!(f32),
        SampleFormat::F64 => build!(f64),
        SampleFormat::I16 => build!(i16),
        SampleFormat::U16 => build!(u16),
        SampleFormat::I32 => build!(i32),
        SampleFormat::U32 => build!(u32),
        SampleFormat::I8 => build!(i8),
        SampleFormat::U8 => build!(u8),
        other => Err(format!("麦克风采样格式暂不支持：{other:?}")),
    }
}

struct CaptureState {
    encoder: OpusEncoder,
    resampler: MonoResampler,
    pending: Vec<f32>,
    stereo: Vec<f32>,
    packet: Vec<u8>,
}

impl CaptureState {
    fn push_capture(
        &mut self,
        mono: &[f32],
        mute: &Arc<AtomicBool>,
        opus_tx: &UnboundedSender<Bytes>,
    ) {
        let mut resampled = Vec::with_capacity(mono.len() + 8);
        for &s in mono {
            self.resampler.push(s, &mut resampled);
        }
        self.pending.extend_from_slice(&resampled);
        while self.pending.len() >= FRAME_SAMPLES {
            if mute.load(Ordering::Relaxed) {
                self.pending.drain(..FRAME_SAMPLES);
                continue;
            }
            for i in 0..FRAME_SAMPLES {
                let s = self.pending[i];
                self.stereo[i * 2] = s;
                self.stereo[i * 2 + 1] = s;
            }
            match self
                .encoder
                .encode(&self.stereo, FRAME_SAMPLES, &mut self.packet)
            {
                Ok(n) if n > 0 => {
                    let _ = opus_tx.send(Bytes::copy_from_slice(&self.packet[..n]));
                }
                Ok(_) => {}
                Err(_) => {}
            }
            self.pending.drain(..FRAME_SAMPLES);
        }
    }
}

struct MonoResampler {
    step: f64,
    next_pos: f64,
    index: u64,
    prev: Option<f32>,
}

impl MonoResampler {
    fn new(src_rate: u32) -> Self {
        Self {
            step: src_rate.max(1) as f64 / RATE as f64,
            next_pos: 0.0,
            index: 0,
            prev: None,
        }
    }

    fn push(&mut self, x: f32, out: &mut Vec<f32>) {
        if self.prev.is_none() {
            self.prev = Some(x);
            out.push(x);
            self.next_pos = self.step;
            self.index = 0;
            return;
        }
        self.index += 1;
        let prev = self.prev.unwrap();
        while self.next_pos <= self.index as f64 {
            let frac = (self.next_pos - (self.index as f64 - 1.0)).clamp(0.0, 1.0) as f32;
            out.push(prev + (x - prev) * frac);
            self.next_pos += self.step;
        }
        self.prev = Some(x);
    }
}

fn build_output_stream(
    device: &cpal::Device,
    config: &cpal::SupportedStreamConfig,
    playback: Arc<Mutex<VecDeque<f32>>>,
) -> Result<cpal::Stream, String> {
    let sample_format = config.sample_format();
    let stream_config: cpal::StreamConfig = config.clone().into();
    let out_rate = config.sample_rate();
    let out_channels = config.channels() as usize;
    let state = Arc::new(Mutex::new(OutputState {
        playback,
        source: VecDeque::new(),
        pos: 0.0,
        step: RATE as f64 / out_rate.max(1) as f64,
    }));
    let err_fn = |err| eprintln!("扬声器播放错误：{err}");
    macro_rules! build {
        ($t:ty) => {{
            let state = state.clone();
            device
                .build_output_stream::<$t, _, _>(
                    stream_config,
                    move |data: &mut [$t], _: &cpal::OutputCallbackInfo| {
                        let mut st = match state.lock() {
                            Ok(g) => g,
                            Err(_) => {
                                for v in data.iter_mut() {
                                    *v = <$t>::from_sample(0.0f32);
                                }
                                return;
                            }
                        };
                        st.fill_output(data, out_channels);
                    },
                    err_fn,
                    None,
                )
                .map_err(|e| format!("打开扬声器失败：{e}"))
        }};
    }
    match sample_format {
        SampleFormat::F32 => build!(f32),
        SampleFormat::F64 => build!(f64),
        SampleFormat::I16 => build!(i16),
        SampleFormat::U16 => build!(u16),
        SampleFormat::I32 => build!(i32),
        SampleFormat::U32 => build!(u32),
        SampleFormat::I8 => build!(i8),
        SampleFormat::U8 => build!(u8),
        other => Err(format!("扬声器采样格式暂不支持：{other:?}")),
    }
}

struct OutputState {
    playback: Arc<Mutex<VecDeque<f32>>>,
    source: VecDeque<[f32; 2]>,
    pos: f64,
    step: f64,
}

impl OutputState {
    fn fill_output<T: SizedSample + FromSample<f32>>(&mut self, data: &mut [T], out_channels: usize) {
        if let Ok(mut queue) = self.playback.lock() {
            while queue.len() >= 2 {
                let l = queue.pop_front().unwrap_or(0.0);
                let r = queue.pop_front().unwrap_or(0.0);
                self.source.push_back([l, r]);
            }
        }
        let frames = data.len() / out_channels.max(1);
        for f in 0..frames {
            let mut l = 0.0f32;
            let mut r = 0.0f32;
            if self.source.len() >= 2 {
                let i = self.pos.floor() as usize;
                if i + 1 < self.source.len() {
                    let frac = (self.pos - i as f64) as f32;
                    let a = self.source[i];
                    let b = self.source[i + 1];
                    l = a[0] + (b[0] - a[0]) * frac;
                    r = a[1] + (b[1] - a[1]) * frac;
                    self.pos += self.step;
                } else {
                    // 缓冲不足时暂停推进读取位置，等新数据到达后继续。
                    self.pos = self.pos.min((self.source.len() - 1) as f64);
                }
            } else {
                self.pos = 0.0;
            }
            let base = f * out_channels;
            if out_channels == 1 {
                data[base] = T::from_sample((l + r) * 0.5);
            } else {
                data[base] = T::from_sample(l);
                data[base + 1] = T::from_sample(r);
                for ch in 2..out_channels {
                    data[base + ch] = T::from_sample(0.0f32);
                }
            }
        }
        let drop_frames = (self.pos.floor() as usize).min(self.source.len().saturating_sub(1));
        if drop_frames > 0 {
            for _ in 0..drop_frames {
                self.source.pop_front();
            }
            self.pos -= drop_frames as f64;
            if self.pos < 0.0 {
                self.pos = 0.0;
            }
        }
        if self.source.len() < 2 {
            self.pos = 0.0;
        }
        if self.source.len() > 64 {
            let extra = self.source.len() - 64;
            for _ in 0..extra {
                self.source.pop_front();
            }
        }
    }
}

/// 对端 Opus 帧解码器；每次 20ms 帧输出双声道 PCM 到播放缓冲。
pub struct RemoteAudioDecoder {
    decoder: OpusDecoder,
    out: Vec<f32>,
}

impl RemoteAudioDecoder {
    pub fn new() -> Result<Self, String> {
        let decoder = OpusDecoder::new(RATE as i32, 2)
            .map_err(|e| format!("创建 Opus 解码器失败：{e}"))?;
        Ok(Self {
            decoder,
            out: vec![0.0f32; FRAME_SAMPLES * 2],
        })
    }

    pub fn decode_into(&mut self, packet: &[u8], playback: &Arc<Mutex<VecDeque<f32>>>) {
        if packet.is_empty() {
            return;
        }
        let n = match self.decoder.decode(packet, FRAME_SAMPLES, &mut self.out) {
            Ok(n) => n,
            Err(_) => return,
        };
        let count = (n * 2).min(self.out.len());
        if let Ok(mut q) = playback.lock() {
            q.extend(self.out[..count].iter().copied());
            // 控制缓冲在 1 秒以内，避免延迟累积。
            let max = RATE as usize * 2;
            while q.len() > max {
                q.pop_front();
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn opus_encode_decode_roundtrip() {
        let mut enc = OpusEncoder::new(RATE as i32, 2, Application::Audio).unwrap();
        let pcm: Vec<f32> = (0..FRAME_SAMPLES * 2)
            .map(|i| ((i as f32) * 0.05).sin() * 0.2)
            .collect();
        let mut packet = vec![0u8; 4000];
        let n = enc.encode(&pcm, FRAME_SAMPLES, &mut packet).unwrap();
        assert!(n > 0);
        let playback = Arc::new(Mutex::new(VecDeque::new()));
        let mut dec = RemoteAudioDecoder::new().unwrap();
        dec.decode_into(&packet[..n], &playback);
        assert!(!playback.lock().unwrap().is_empty());
    }
}
