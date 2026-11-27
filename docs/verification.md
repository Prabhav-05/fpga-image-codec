# Verification

From the repository root, use `python python/selftest.py` for a quick numerical check and `python python/ieee1180.py` for the IDCT accuracy test. Install the packages listed in `requirements.txt` first.

Generate RTL vectors with `python python/run_all.py` before running a simulator. The model reads quantizer and IDCT constants directly from `rtl_fixed/`.

| Test | Command from the repository root |
|---|---|
| Quick XSim regression | `vivado -mode batch -source sim/run_vivado.tcl -tclargs rtl_fixed quick` |
| Full XSim regression | `vivado -mode batch -source sim/run_vivado.tcl -tclargs rtl_fixed full` |
| Verilator regression (5.026 or newer) | `bash sim/run_verilator.sh` |
| Tier 1 BRAM integration (PowerShell) | `./fpga_codec_r3/tb/run_dataflow.ps1` |

The integration runner checks all compressed words and reconstructed pixels for two images at four quality levels and exercises the display-facing BRAM ports. It preloads Cameraman and synthetic noise from the generated vectors. Pass `-VivadoBin` if the XSim tools are outside PATH.

The UART build adds the PS firmware and a real board transfer to this verification path. Use the [board setup guide](../fpga_codec_r3/sw/README.md) to run it. The standalone Tier 1 build uses two synthetic BRAM fixtures with matching CRCs, which can be regenerated from the checked-in image memory with `python fpga_codec_r3/model/gen_board_refs.py`.
