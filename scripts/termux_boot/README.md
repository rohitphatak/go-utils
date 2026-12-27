# Termux boot startup

Install the Termux:Boot app, then copy this folder's startup script to
Termux's boot directory:

```sh
mkdir -p "$HOME/.termux/boot"
cp scripts/termux_boot/start_node_exporter.sh "$HOME/.termux/boot/"
chmod 700 "$HOME/.termux/boot/start_node_exporter.sh"
```

The script starts `$HOME/node_exporter/node_exporter`, logs to
`$HOME/node_exporter/node_exporter.log`, and stores its PID in
`$HOME/node_exporter/node_exporter.pid`. It also acquires `termux-wake-lock`
before startup so Android is less likely to suspend the process. The lock
remains active while Termux is running; release it from Termux with
`termux-wake-unlock` if needed.

If node_exporter should listen on a
non-default address or port, edit `start_node_exporter.sh` and add the
desired arguments to the `nohup "$NODE_EXPORTER"` line.
