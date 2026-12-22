# Source this file from .zshrc. All shell settings stay local to necro.
function necro {
    emulate -L zsh
    local action=${1-help} name=${2-}
    local directory=/Library/LaunchDaemons
    local -a files

    case $action in
        help|-h|--help)
            (( $# <= 1 )) || { print -u2 'Usage: necro help'; return 2; }
            print -r -- 'Usage: necro add NAME EXECUTABLE [ARG ...]
       necro start|stop|restart|status|logs|remove NAME
       necro list
       necro help'
            return 0 ;;
        list)
            if (( $# == 1 )); then
                files=("$directory"/local.*.plist(N))
                if (( $#files )); then
                    print -rl -- "${files[@]}"
                fi
                return 0
            fi
            print -u2 'Usage: necro list'
            return 2 ;;
        add)
            (( $# >= 3 )) || { print -u2 'Usage: necro add NAME EXECUTABLE [ARG ...]'; return 2; }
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
        local file
        for file in "$directory"/local.necro.*.plist(N); do
            if [[ ${file:l} == ${plist:l} ]]; then
                print -u2 -r -- "Service already exists: $name"
                return 1
            fi
        done

        local executable=$1 username
        shift
        if [[ $executable != */* ]]; then
            executable=$(whence -p -- "$executable") || executable=''
        fi
        if [[ ! -f $executable || ! -x $executable ]]; then
            print -u2 'Expected an executable file'
            return 1
        fi
        # Leave .. for the kernel to resolve after any symlinks.
        [[ $executable == /* ]] || executable="$PWD/$executable"
        username=$(/usr/bin/id -un) || return 1

        # launchd opens the log as UserName, including on the first boot.
        log="$HOME/Library/Logs/$label.log"
        /bin/mkdir -p "${log:h}" || return 1
        if [[ -L $log || ! -w ${log:h} || ( -e $log && ( ! -f $log || ! -w $log ) ) ]]; then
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
            for arg in "$executable" "$@"; do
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
            if [[ $log == "/var/log/$label.log" ]]; then
                # Older installations used a system log.
                /usr/bin/sudo /usr/bin/tail -f "$log"
            else
                /usr/bin/tail -f -- "$log"
            fi ;;
        remove)
            local diagnostic rc
            if diagnostic=$(/usr/bin/sudo /bin/launchctl print "$target" 2>&1 >/dev/null); then
                /usr/bin/sudo /bin/launchctl bootout "$target" || return 1
            else
                rc=$?
                # launchctl print returns 113 for a service absent from the domain.
                if (( rc != 113 )); then
                    print -u2 -r -- "$diagnostic"
                    return "$rc"
                fi
            fi
            /usr/bin/sudo /bin/rm "$plist" ;;
    esac
}
