//! 自研 MTProto 2.0 协议层，替换 Telegram 官方 TDLib。

pub mod auth;
pub mod crypto;
pub mod mtp;
pub mod proxy;
pub mod secret;
pub mod rpc;
pub mod schema;
pub mod tl;
pub mod transport;

pub mod srp;
