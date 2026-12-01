# Baikal Gigabit Ethernet drivers (`mtsx` and `mts`)

Drivers for the Gigabit Ethernet of the PS4 Baikal southbridge — PCI `104d:90d8`, function `0000:00:14.1`.
Written for this project from reverse engineering (not mainline code, not a copy of the Orbis FreeBSD driver).
License `GPL-2.0`.

| Driver | Files | Config | Role |
|---|---|---|---|
| **`mtsx`** | `mtsx.c`, `mtsx_desc.h` | `CONFIG_MTSX=m` | **The working driver.** Adopts the MAC/PHY as the Orbis firmware left them (no cold init, no PHY calibration, no glue reset), clears the shutdown residue in C45 register `0x0147.1e` and brings the link up. Real MAC, DHCP, verified transfers. Loaded at boot by `/etc/modules-load.d/mtsx.conf` |
| `mts` | `mts.c`, `mts.h` | `CONFIG_MTS_GBE` | Legacy cold-init driver, kept for diagnostics. Blacklisted in the image (`blacklist mts`, `module_blacklist=mts`) |

Both bind the same PCI device: **never load them together**.

## Build

`kernel/00-build-kernel-7.0.sh` applies `mts-baikal-gbe-driver.patch` + `mts-baikal-kconfig.patch` and copies the
files of this folder into `drivers/net/ethernet/sony/`; the modules come out of the normal module build and the
distro installs them with `modules_install`. The `mts.c`/`mts.h` inside the patch must match this folder: the build
compares them and stops if they differ (regenerate the patch from a clean tree after editing).

Never copy a `.ko` to the console by hand: the image must use the modules of the build.

## Why not `sky2`

The Orbis has two different GbE drivers: `msk`/`mskc` (Marvell Yukon, Aeolia/Belize — Linux `sky2`) and
**`mts`/`mtsc_pci`** (Baikal). They are different silicon: `sky2` reads `B2_CHIP_ID` at `BAR0+0x11b`, finds `0x00`
and aborts, and forcing it to probe this device froze the PCIe bus and the video.

## Legacy `mts` reference

### Parâmetros do módulo

| Param | Default | Efeito |
|---|---|---|
| `stage` | `4` | escada de bring-up (§6) |
| `force_mac_reset` | `0` | roda a rotina de stop antes do init |
| `enable_carrier` | `1` | detecção de carrier/link |
| `enable_rx` | `1` | recepção ligada |
| `enable_tx` | `1` | transmissão ligada |
| `poll_interval_ms` | `10` | timer de polling (NAPI por software, já que a IRQ não chega) |
| `enable_phy_calib` | `1` | calibração PHY (Orbis `dc5a0ba0`) |
| `enable_phy_calib_table` | `1` | tabela indexada `0x1bc`–`0x1d4` (SAFE, 128 entradas) |
| `force_carrier` | `0` | força carrier ON para testar TX/RX via DMA |
| `irq_mask` | `0x0` | valor escrito em `BAR0+0x54` (IMR); `0` = tudo mascarado |
| `irq_storm_threshold_ms` | `0` | janela da guarda de tempestade de IRQ (`0` desliga) |
| `irq_storm_max_count` | `5000` | IRQs permitidas na janela antes de desligar a linha |
| `hold_val` | `0x1` | valor do hold da GBE (`0x180020`) / pulse (`0x180074`) |

Exemplo (o padrão do projeto é `stage=4`):

```bash
insmod /tmp/mts.ko stage=4 hold_val=0x10 enable_phy_calib_table=0
```

### Escada de bring-up (`stage`)

Existe porque este hardware já congelou vídeo e travou boot em tentativas anteriores.
`pci_set_master()` só entra no **stage 4**, depois de os anéis apontarem para memória
do Linux (os anéis herdados do Orbis ficam em `0x10000000`/`0x10004000`, que o Linux
usa como System RAM).

| stage | O que faz |
|---|---|
| 0 | só probe: mapeia BAR0/glue, sem escrita |
| 1 | + dump de registradores e sonda MDIO |
| 2 | + `dma_set_mask_and_coherent(32 bits)`, aloca anéis e buffers, programa `0x3c/0x40/0x44/0x48` + `0x34/0x38`, cria os sysfs |
| 3 | + `mts_mac_enable()` e escreve a IMR (`0x54`) |
| 4 | + `pci_set_master()`, `bpcie_assign_irqs()`, `request_irq()`, MAC da SPM, `register_netdev()` |

---

### Mapa do hardware

### BARs usados

| Região | Onde | Para quê |
|---|---|---|
| BAR0 (4 KB) | `0000:00:14.1` | registradores do MAC/MDIO/contadores |
| BAR2 (2 MB em `0xc8800000`) | glue `0000:00:14.4` | clock/reset: `0x10a030`, hold `0x180020`, pulse `0x180074` |
| BAR4 | glue `0000:00:14.4` | efuse de calibração do PHY (`bar4+0xC000+off`, mesmo padrão do SATA) |
| SPM (`resource 5` da função MEM) | `BPCIE_SPM_BP_BASE` | MAC address real (`ioremapped`, 6 bytes) |

⚠️ `BAR0` tem **4 KB** — mapear 16 KB (como o `sky2` fazia) gera
`resource sanity check ... spans more than 0000:00:14.1`. Use `pci_resource_len()`.

### Registradores da BAR0 (`mts.h`)

Procedência: `[RE]` = decompilação do Orbis 12.52; `[MEDIDO]` = varredura da BAR0 ao
vivo (1024/1024 dwords, 3 passadas, tabela `bar0_register_map` no SQLite); `[?]` =
desconhecido, **não escrever**.

| Offset | Macro | Notas |
|---|---|---|
| `0x00` | `MTS_MDIO` | comando/status MDIO; `0x8000` = clear busy / ready (half baixo) |
| `0x04` | `MTS_LINK_STATUS` | bit 0 = link, `[3:2]` = speed, bit 6 = full duplex |
| `0x10` | `REG_10` | `0x00000085`; bit 4 = carrier control (comutado no `trigger_phy_trigger` 2) — **cuidado: já causou tela preta fora de hora** |
| `0x14` | `REG_14` | `0x00002ccc` |
| `0x18` | `REG_18` | `0x443f695f` (pedaço do MAC) |
| `0x1c` | — | trigger do MAC/PHY: escrever `0x80000000`, poll do bit 17 (`0x20000`) |
| `0x30` | `REG_30` | `0x10100` |
| `0x34` | `MTS_MAC_EN1` | enable core 1 — **write-only** (lê 0), one-shot |
| `0x38` | `MTS_MAC_EN2` | enable core 2 — após enable lê `0x8` |
| `0x3c` | `TX_RING_PTR` | ponteiro corrente TX (hardware avança) |
| `0x40` | `RX_RING_PTR` | ponteiro corrente RX |
| `0x44` | `TX_RING_BASE` | base física do anel TX |
| `0x48` | `RX_RING_BASE` | base física do anel RX |
| `0x50` | `REG_50` | `0x02` → `0x42` após enable |
| `0x54` | `MTS_IMR` | máscara de interrupção |
| `0x5c` | `REG_5C` | `0x00100054` → `0x00101000` |
| `0x70` | `REG_70` | `0x00014000` → `0x00014003` |
| `0x74` | `REG_74` | `0x2277` |
| `0x7c` | `MTS_CLOCK` | `0x017d7840` = 25 MHz (MAC clocado) |
| `0xac` | `REG_AC` | `9` |
| `0x100/0x104` | `CNT_PKTS/BYTES` | estatísticas **clear-on-read** |
| `0x118` | — | `CHIP_ID` nos bytes `[1:0]` (`00 00` = power-gated; volátil, não usar como estado) |
| `0x128/0x12c` | `CNT_PKTS2/BYTES2` | idem |
| `0x140`–`0x200` | `PHY_*` | calibração do PHY (`0x200` **nunca** escrever) |

### Anéis DMA

| Item | Valor |
|---|---|
| Descritores | 256 por anel, 16 B cada → 4 KB por anel |
| Buffers RX | 256 × 1536 B (`0x600`) = 384 KB |
| Bits do descritor | `31` OWN, `30` WRAP, `29` SOP, `28` EOP, `[10:0]` tamanho |
| TX | `desc[0] = 0x80000000` (OWN=hw), `desc[+8] |= 0xffff0000` |
| RX | `desc[0] = 0x80000600`, `desc[+4] =` físico do buffer, último com WRAP |
| Ordem | anéis → `0x3c/0x44` → `0x40/0x48` → `0x34`/`0x38` → IMR → **só então** `pci_set_master()` |

---
## MDIO (as the firmware does it)

- **Clause 22:** read `reg<<8 | 0x4000`, write `value<<16 | reg<<8 | 0x2000` (no PHY address field); completion is
  bit 15 **set**. The PHY always answers Clause 22 (PHYID1 `0x03a2`, MediaTek).
- **Clause 45:** data-phase write opcode is `0x60`; "packed" register addresses decode as `packed >> 16`. MMD 1/3
  read as zero and the firmware never uses them.

## Diagnóstico por sysfs

Criados no `stage >= 2` em `/sys/bus/pci/devices/0000:00:14.1/`:

| Atributo | O que mostra/ Faz |
|---|---|
| `mts_regs` (RO) | registradores-chave, contadores, descritores RX ao redor do `rx_idx`, hexdump dos buffers RX, linhas MDIO/Clause 22 |
| `trigger_rmu` (RW) | envia quadro RMU de 34 B: `1` = fase 1 (`cmd=0x0000`), `2` = fase 2 (`cmd=0x800b`), `3` = comuta bit 4 do `0x10`, `4` = sub-header `0x9807` |
| `trigger_pci` (RW) | relê estado PCI/`pci_set_master` sem reload |
| `trigger_loopback` (RW) | frame de loopback interno do MAC |
| `trigger_phy_trigger` (RW) | 1 = `0x1c = 0x80000000` + poll bit 17; 2 = comuta `0x10` bit 4; 3 = sequência completa Orbis; 4 = restart Clause 22 + AN (`0x1200`); 7 = força 10M FD; 9 = força link no `0x04`; 10 = dump Marvell 16–31; 11 = RGMII RX clock delay |
| `trigger_rx_clean` (RW) | roda o `mts_rx_clean()` sob demanda |

## Safety rules (legacy `mts`)

- Never write `0` to `BAR0+0x34`/`0x38`. Stop = write `2` (bit 1, soft reset) and poll until it clears.
- Never write `BAR0+0x200` (locks the MAC enable until the next power cycle).
- Never sweep ICC minors with `data=1` (resets the console).
- Writing `BAR2+0x10a030` early in boot freezes the southbridge and the video.
- Hold registers are write-only (GbE hold `0x180020`, pulse `0x180074`).
