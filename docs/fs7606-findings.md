# Synaptics FS7606 (USB 06CB:00E9): protocol analysis and Linux support findings

Test machine: HP EliteBook x360 1040 G8 (BIOS T93 01.25.00).
Analysis date: 2026-11-28. Method: USB captures of the Windows driver
(USBPcap; captures not published) diffed against the libfprint
`synaptics` driver source, followed by a live test under Linux.

## The headline: on Windows, the conversation is encrypted end to end

Every bulk transfer between the Windows driver and the sensor is a
**TLS-shaped record**:

- Byte 0: `0x17` (TLS application data). Bytes 1–2: `0x03 0x03`.
  Bytes 3–4: big-endian length that accounts for the rest of the
  record **exactly**.
- In a 249-second capture covering template removal, a full
  enrollment, a successful verify, and a rejected verify: 552 of 564
  non-empty bulk payloads match this framing directly; the other 12
  are records split at the 64-byte USB packet boundary. Reassembled,
  **100% of bulk traffic is TLS records**. A second capture (biometric
  service restart, ~10 s): 60 of 60.
- Per-record overhead is ~21 bytes (5 header + 16 authentication tag,
  implicit nonce) — the smallest record (30 B) then carries a 9-byte
  plaintext, exactly a minimal protocol frame (see below). Consistent
  with an AEAD-sealed channel (TLS 1.2-style AES-GCM or Synaptics'
  TLS-derived secure channel). The exact cipher suite cannot be
  determined from ciphertext.

**No handshake records (0x16) appear in either capture** — not even in
the service-restart capture, where application data was flowing 67 ms
after the driver came back. The secure session therefore survives a
service restart and is established (or resumed) outside anything
captured: at driver load/boot, at first use, or from long-lived
pairing keys. Key establishment remains an open forensic question —
and, per the resolution below, a moot one for Linux support.

## What is NOT encrypted

- **Interrupt endpoint (0x83):** plaintext 7-byte event frames,
  `01|02 00 00 00 00 00 01 XX`, where XX is a rolling counter. These
  are finger/state event notifications; each one triggers a host
  command cycle.
- **One vendor control read:** bmRequestType 0xC0, bRequest 0x14,
  returns 2 bytes `01 00`. Purpose unknown (channel/pairing state
  query is a guess, labelled as such).

## Traffic shape (ciphertext lengths only)

- Service-restart capture (idle): a repeating rhythm ~6 times in 10 s —
  interrupt event → OUT 38 → IN 47 → OUT 66 → IN 95, with occasional
  OUT 30/34/46 → IN 31/111, the 111-byte replies landing ~140–570 ms
  later (sensor processing time).
- Main capture: dense activity in two windows — remove+enroll (~35 s,
  ~980 sensor records) and lock-screen verifies (~270 records). One
  command/response pair dominates the enroll: OUT 66 (126×) → IN 95
  (126×). Under the ~21-byte overhead and libfprint's framing
  constants, those decode to a ~36-byte-payload command and a
  ~64-byte-payload response — plausibly the per-touch capture/status
  cycle. Inference, labelled as such; ciphertext lengths cannot prove
  which protocol message IDs are inside.
- Total sensor payload across the main capture: ~34.9 KB in 1,266
  records (558 bulk OUT, 570 bulk IN, 128 interrupts).

## What libfprint speaks: plaintext BMKT

The libfprint synaptics driver (© Synaptics Inc, 2019,
vendor-contributed) implements the BMKT protocol **in plaintext** —
there is no TLS or crypto code anywhere in the driver:

- Command wire format: 1-byte firmware header + BMKT frame (`0xFE`,
  seq, msg_id, payload_len, payload, CRC32) = payload_len + 9 bytes.
- Response wire format: 2-byte firmware header + BMKT frame =
  payload_len + 10 bytes.
- Its very first act on probe/init is a plaintext `BMKT_CMD_FPS_INIT`
  (0x11, no payload).
- Command vocabulary includes enroll (0x51), identify (0x61), verify
  (0x65), delete (0x81), get version (0xB1), sensor status (0xD1) —
  and, notably, **pairing**: `QUERY_PAIRING` (0xC5) and
  `DISABLE_PAIRING` (0xC2). Host↔sensor pairing is a designed-in
  feature of this protocol family; the encrypted channel seen on
  Windows is what a paired link looks like.
- The driver nonetheless **claims PID 0x00E9** (the FS7606) in its ID
  table, alongside the FS7605 PIDs (0x00C4/0x00DF) that are
  known-working in plaintext.

## The gap, precisely — and its resolution

The Windows stack never sends a single plaintext BMKT byte to this
sensor; libfprint can only send plaintext BMKT. Three possibilities
were considered: (1) the sensor accepts plaintext when not driven by a
paired host, making the Windows encryption a host-stack policy;
(2) the sensor requires the secure channel but pairing is open to any
host; (3) pairing is locked to OEM/Microsoft-provisioned keys — the
historical "not supportable" wall for this family.

**The captures cannot decide between these; a live Linux test can,
and did: possibility (1) is true for this unit.**

Under Ubuntu 26.04 (libfprint 1.95.1, Ubuntu build `1.95.1+tod1`;
fprintd 1.94.5), with no changes to libfprint:

- `fprintd-enroll` completed with live, sensor-driven stage reports
  (stage-passed ×5, a run of retry-scan results while the chip judged
  scan quality, further stages, enroll-completed) — a template was
  created on the chip.
- The print persisted and listed.
- `fprintd-verify` returned **verify-match**: the chip captured a
  fresh scan and matched it on-chip.

Enroll stages and the match verdict are generated from sensor
responses and cannot be produced from host-side state, so this
settles the question: **plaintext BMKT is fully functional on this
FS7606** — init, enroll with on-chip template creation, and
identify/verify with on-chip matching. The encrypted channel in the
Windows captures is a Windows-stack policy, not a sensor requirement,
at least on this unit's firmware. Windows' own enrollment is not
visible to the plaintext session (separate security context), and
vice versa.

### A methodological warning for anyone repeating this test

`fprintd-list` is **not** evidence either way for this driver. The
synaptics driver implements no enrolled-fingers query (no list vfunc;
it never sends the protocol's get-enrolled-fingers command), so
fprintd answers list requests from its own host-side print store —
which is empty until something enrolls *through fprintd*, regardless
of the sensor's state. An early pass at this analysis over-claimed
exactly there and had to be retracted; the enroll/verify pair above
is the decisive test. A wrong-finger verify (expected: no match)
remains the recommended negative control.

## Implications

- **Linux:** the FS7606 in this machine works today with stock
  libfprint/fprintd. The device's "unsupported" reputation appears to
  be inherited from the Windows channel's appearance rather than from
  the sensor's actual requirements — at minimum, it does not hold for
  this unit/firmware, and the question is worth re-asking per unit.
- **macOS (this project's other half):** a userspace driver speaking
  plaintext BMKT over IOKit is a viable route to this sensor, with no
  secure-channel implementation required. That work proceeds on the
  protocol as libfprint implements it.
- **Open question, now moot for support purposes:** how the Windows
  stack establishes its secure session (no handshake in any captured
  window). The Windows driver package would be the forensic target if
  it ever matters.
