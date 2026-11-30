# iSmart branch resilience lab

Run from the repository root on Windows with Node.js 22, MongoDB Server, OpenSSL and the backend dependencies already installed.

```powershell
$env:ISMART_LAB_PASSWORD = Read-Host -MaskInput 'Password for the local demo account'
$env:ISMART_LAB_OPENSSL = 'C:\Program Files\Git\usr\bin\openssl.exe'
node tools/branch_lab/run.js --keep
Remove-Item Env:ISMART_LAB_PASSWORD
```

The launcher creates a fresh database, API process, disposable TLS key and demo chat under its reported run directory. It copies the backend source into that directory, runs with the lab configuration and binds the database and API to loopback. The default username is `demo_user`. To put the lab on a VMware host-only network, set `ISMART_LAB_BIND` to the host's IPv4 address on `VMnet1`, then use the printed gateway as the application's API address. The default gateway port is 52172.

The branch gateway forwards the application's TCP traffic through a local TLS tunnel. The weak profile adds 320–440 ms of delay per direction and limits aggregate upload to 12 KiB/s and download to 24 KiB/s. Effective throughput is lower with small chunks, congestion and round trips. The down profile closes live connections and rejects new ones. This setup reproduces slow and intermittent application traffic without depending on a branch OpenVPN configuration.

With `--keep`, change `link-profile.txt` in the run directory to `normal`, `weak`, `severe` or `down` while the app is active. Start with `--severe` for 750–1200 ms of delay per direction and aggregate upload at 4 KiB/s and download at 8 KiB/s. To run alongside another lab, set a different `ISMART_LAB_PORT` and an existing `ISMART_LAB_ROOT` directory. Use `Ctrl+C` in the runner to stop its processes. `--no-test --keep` starts an interactive lab without running the automated scenarios. `results.json` records timings and the verified transfer size without logging authentication tokens.

The automated scenario covers login, the chat list, live message delivery, connection loss and reconnection, idempotent resending, attachment upload, range resumption and an update check with no release. For desktop UI testing, use an isolated Windows VM configured for 1,024 MiB and one CPU, with graphics acceleration disabled and a host-only adapter. The packaged app on Windows 7 enables software rendering automatically.

Use `--profile=rtt-2000` to set 40 KiB/s in each direction and a simulated propagation round trip of 1,800–2,000 ms. Use `--profile=rtt-2800` for 20 KiB/s in each direction and 2,200–2,800 ms. Both profiles record sample HTTP round trips and test text confirmation while a 512 KiB attachment uses the same shaped link. These figures include HTTP and application overhead and can exceed the selected propagation range when other traffic is queued. The link profile can be switched without rebuilding clients.

`memory_job.py` runs a chosen Windows lab executable under a process-tree commit limit and reports peak committed memory. Run it on a Windows host for an additional bounded startup test. The process-tree limit measures a different constraint from the guest's total physical RAM.
