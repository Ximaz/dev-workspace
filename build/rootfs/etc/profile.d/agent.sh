# What the agent installs for itself goes to the home directory: nothing else is writable or kept.
export NPM_CONFIG_PREFIX=$HOME/.local BUN_INSTALL=$HOME/.bun
case ":$PATH:" in *":$HOME/.cargo/bin:"*) ;; *) PATH=$HOME/.local/bin:$HOME/.cargo/bin:$HOME/go/bin:$HOME/.bun/bin:$PATH ;; esac

# A forwarded ssh agent has a new socket at each connection: keep one path that tmux and a running opencode can follow.
# ponytail: the last connection wins, and takes the socket with it when it ends, even if an older one is still open.
if [ -S "${SSH_AUTH_SOCK:-}" ] && [ "$SSH_AUTH_SOCK" != /etc/agent/ssh-agent.sock ]; then
  ln -sf "$SSH_AUTH_SOCK" /etc/agent/ssh-agent.sock && export SSH_AUTH_SOCK=/etc/agent/ssh-agent.sock
fi
