# ADR 0002: EC Line EC-PM-80320 physical POS adapter

Status: Accepted for M3/M4-H0 diagnostic bring-up

## Detected hardware

The target iMac reports IEEE-1284 model `EC-PM-80320`, manufacturer string
`EC Printer`, USB manufacturer `Jolimark`, vendor/product `1ba0:2204`, and
`CMD:ESC/POS`. The device is USB-attached. No EC Line CUPS queue, PPD, vendor
driver, resident helper, or local print service was present at audit time.
Altos Cloud POS remains untouched and is evidence only that this printer and
its printer-driven drawer work on this Mac.

## Decision

Apollo uses a separate raw CUPS queue named `Apollo_EC_PM_80320`. Swift owns a
model-specific `ECLinePrinterAdapter`; React sends only structured
`ReceiptDocument` jobs through Bridge v1. No raw bytes, USB endpoints, serial
ports, paths, or shell commands are exposed to web content.

The native adapter rasterizes the complete receipt to monochrome. The real
80 mm profile uses 576 printable dots at 203 DPI; the conceptual 58 mm profile
uses 384 dots and is centered by the printer command stream. This avoids an
unverified text code page and makes Spanish accents, MXN, and PNG branding use
one deterministic path.

The EC-PM-80320 manual documents:

- ESC/POS emulation and 576 dots at 203 DPI;
- raster image command `GS v 0`;
- print/feed command `ESC d n`;
- full/partial cut command `GS V m` (`m=0` full, `m=1` partial);
- cash-drawer pulse `ESC p m t1 t2`, with two-millisecond time units;
- an RJ-11 cash-drawer connector with drive outputs and an open/closed signal.

Technical sources:

- EC Line official Spanish manual:
  <https://www.eclinepos.com/Descargas/Manuales/Impresoras/Manual-EC-PM-80320.pdf>
- EC Line service manual:
  <https://ecline.com.hk/admin/upload/product/userManual/89.pdf>

## Honest result semantics

CUPS acceptance is `accepted`, not proof that paper printed. A lost response is
not automatically retried. `printJobId` is retained locally to reject
controllable duplicate submissions.

The drawer command returns `pulse_sent`; it never asserts physical `open`.
Drawer status remains `unknown` until the hardware sensor can be read through a
documented transport. The diagnostic pulse is compiled only into Debug,
requires explicit local opt-in, uses a two-second anti-hammering cooldown, and
is unavailable to normal browsers. Release production drawer control remains
denied until a backend Hardware Action Grant exists.

## Branding

`ticket-logo` is the only local logo asset id. `NSOpenPanel` accepts PNG only;
Swift additionally validates UTType, PNG signature, real decode, size, and
dimensions. The app copies the asset into private Application Support using
atomic replacement. A fixed custom URL scheme serves only that asset to the
WKWebView preview and does not expose a filesystem bridge.
