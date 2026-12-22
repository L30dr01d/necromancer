# Source this file from .zshrc. All shell settings stay local to necro.
function necro {
    emulate -L zsh
    local action=${1-help} name=${2-}
    local directory=/Library/LaunchDaemons file

    case $action in
        help|-h|--help)
            (( $# <= 1 )) || { print -u2 'Usage: necro help'; return 2; }
            print -r -- 'Usage: necro add NAME [KEY=VALUE ...] COMMAND [ARG ...]
       necro start|stop|restart|status|logs|remove NAME
       necro list
       necro help'
            return 0 ;;
        list)
            (( $# == 1 )) || { print -u2 'Usage: necro list'; return 2; }
            for file in "$directory"/local.*.plist(N); do
                print -r -- "$file"
            done
            return 0 ;;
        add)
            (( $# >= 2 )) || { print -u2 'Usage: necro add NAME [KEY=VALUE ...] COMMAND [ARG ...]'; return 2; }
            shift 2 ;;
        start|stop|restart|status|logs|remove)
            (( $# == 2 )) || { print -u2 "Usage: necro $action NAME"; return 2; } ;;
        *) print -u2 'Usage: necro help'; return 2 ;;
    esac

    if [[ -z $name || $name == *[^a-zA-Z0-9_-]* ]]; then
        print -u2 'Expected a service name containing only letters, digits, _ or -'
        return 2
    fi
    local label="local.necro.$name"
    local plist="$directory/$label.plist" log

    if [[ $action == add ]]; then
        if (( EUID == 0 )); then
            print -u2 'Run necro add as a regular user'
            return 1
        fi
        for file in "$directory"/local.necro.*.plist(N); do
            if [[ ${file:l} == ${plist:l} ]]; then
                print -u2 -r -- "Service already exists: $name"
                return 1
            fi
        done

        # Let env resolve the command at launch using the registering shell's PATH.
        local -a assignments=("PATH=$PATH")
        while (( $# )) && [[ $1 == *=* ]]; do
            assignments+=("$1")
            shift
        done
        if [[ -z $1 ]]; then
            print -u2 'Expected a command after the service name and any KEY=VALUE pairs'
            return 2
        fi
        local username
        username=$(/usr/bin/id -un) || return 1

        local log_dir="$PWD/logs"
        log="$log_dir/$label.log"
        /bin/mkdir -p "$log_dir" || return 1
        if [[ ! -w $log_dir || -L $log || ( -e $log && ( ! -f $log || ! -w $log ) ) ]]; then
            print -u2 -r -- "Cannot write service log: $log"
            return 1
        fi

        # Build locally, then publish a complete root-owned file without replacing a job.
        local tmp staged='' arg
        tmp=$(/usr/bin/mktemp /tmp/necro.XXXXXXXX) || return 1
        {
            /usr/bin/plutil -create xml1 "$tmp" || return 1
            /usr/bin/plutil -insert Label -string "$label" "$tmp" || return 1
            /usr/bin/plutil -insert UserName -string "$username" "$tmp" || return 1
            /usr/bin/plutil -insert WorkingDirectory -string "$PWD" "$tmp" || return 1
            /usr/bin/plutil -insert RunAtLoad -bool YES "$tmp" || return 1
            /usr/bin/plutil -insert KeepAlive -bool YES "$tmp" || return 1
            /usr/bin/plutil -insert StandardOutPath -string "$log" "$tmp" || return 1
            /usr/bin/plutil -insert StandardErrorPath -string "$log" "$tmp" || return 1
            /usr/bin/plutil -insert ProgramArguments -array "$tmp" || return 1
            for arg in /usr/bin/env "${assignments[@]}" "$@"; do
                /usr/bin/plutil -insert ProgramArguments -string "$arg" -append "$tmp" || return 1
            done
            /usr/bin/plutil -lint -s "$tmp" || return 1
            staged=$(/usr/bin/sudo /usr/bin/mktemp "$directory/.necro.XXXXXXXX") || return 1
            /usr/bin/sudo /usr/bin/install -o root -g wheel -m 644 "$tmp" "$staged" || return 1
            /usr/bin/sudo /bin/link "$staged" "$plist" || return 1
        } always {
            /bin/rm -f "$tmp"
            if [[ -n $staged ]]; then
                /usr/bin/sudo /bin/rm -f "$staged"
            fi
        }
        print -r -- "Installed $plist"
        return 0
    fi

    # A sentinel preserves any trailing newlines during command substitution.
    local stored target="system/$label"
    if [[ ! -f $plist || -L $plist ]] ||
       ! stored=$(/usr/bin/plutil -extract Label raw -expect string -n -o - "$plist" && print -rn -- .) ||
       [[ $stored != "$label." ]]; then
        print -u2 -r -- "No matching Necromancer service: $name"
        return 1
    fi

    case $action in
        start)   /usr/bin/sudo /bin/launchctl bootstrap system "$plist" ;;
        stop)    /usr/bin/sudo /bin/launchctl bootout "$target" ;;
        restart) /usr/bin/sudo /bin/launchctl kickstart -k "$target" ;;
        status)  /usr/bin/sudo /bin/launchctl print "$target" ;;
        logs)
            log=$(/usr/bin/plutil -extract StandardOutPath raw -expect string -o - "$plist") || return 1
            /usr/bin/tail -f -- "$log" ;;
        remove)
            local diagnostic rc=0
            diagnostic=$(/usr/bin/sudo /bin/launchctl print "$target" 2>&1) || rc=$?
            case $rc in
                0)   /usr/bin/sudo /bin/launchctl bootout "$target" || return 1 ;;
                113) ;; # Already unloaded
                *)   print -u2 -r -- "$diagnostic"; return "$rc" ;;
            esac
            /usr/bin/sudo /bin/rm "$plist" ;;
    esac
}
