# llama-swap / Gufo / llama.cpp aliases for ~/.bashrc
# Adjust the paths if you cloned the repo somewhere other than ~/AI/llama-swap.

alias llm_start='systemctl --user start llama-swap.service'
alias llm_stop='systemctl --user stop llama-swap.service'
alias llm_restart='systemctl --user restart llama-swap.service'
alias llm_logs='journalctl --user -u llama-swap.service -f'
alias llm_status='$HOME/AI/llama-swap/status.sh'
alias llm_unload='$HOME/AI/llama-swap/unload.sh'
alias llm_config='$HOME/AI/llama-swap/swap_config_tui.sh'
alias llm_load='$HOME/AI/llama-swap/swap_config_tui.sh'
alias llm_swap_config_cli='$HOME/AI/llama-swap/swap_config.sh'
alias llm_install='$HOME/AI/llama-swap/install-llama-server.sh'
alias llm_params='$HOME/AI/llama-swap/set-optimal-params-swap.sh'
alias llm_extensions='$HOME/AI/llama-swap/gufo_extensions.sh'
alias llm_swap_update='$HOME/AI/llama-swap/update-llama-swap.sh'
alias gufo_update='$HOME/AI/llama-swap/update-gufo.sh'
alias llamacpp_update='$HOME/AI/llama-swap/update-llamacpp.sh'
alias llm_updates='$HOME/AI/llama-swap/update-check.py'
