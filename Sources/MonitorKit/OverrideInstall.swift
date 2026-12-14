import Foundation

extension NativeOverride {
    /// Only numeric model IDs, SHA-256 digests and base64 payloads enter this
    /// command. No user filenames or raw EDID/name strings reach the shell.
    func script(install data: Data?, replacing original: Data?) throws -> String {
        guard model.vendor > 0, model.model > 0 else { throw DDCError.noChannel }
        var command = """
            set -eu
            PATH=/usr/bin:/bin:/usr/sbin:/sbin
            export PATH
            umask 022
            fail() { printf '%s\\n' "$1" >&2; exit 1; }
            safe() {
                [ ! -L "$1" ] && [ "$(/usr/bin/stat -f %u "$1")" = 0 ] || fail 'Небезопасный путь.'
                perm=$(/usr/bin/stat -f %Lp "$1")
                [ $((0$perm & 0022)) -eq 0 ] || fail 'Путь доступен для записи другим пользователям.'
            }
            directory() {
                [ ! -L "$1" ] || fail 'Ссылка вместо каталога.'
                if [ ! -e "$1" ]; then /bin/mkdir -m 755 "$1"; fi
                [ -d "$1" ] || fail 'Нет каталога.'
                safe "$1"
            }
            fingerprint() {
                if [ ! -e "$1" ]; then printf -- '-'; return; fi
                [ -f "$1" ] || fail 'Нужен обычный файл.'
                safe "$1"
                line=$(/usr/bin/shasum -a 256 "$1")
                printf '%s' "${line%% *}"
            }
            safe /Library
            base=/Library
            for part in Displays Contents Resources Overrides '\(vendorDirectory)'; do
                base="$base/$part"
                directory "$base"
            done
            dest="$base/\(filename)"
            [ ! -L "$dest" ] || fail 'Ссылка вместо файла настроек.'
            folder='/Library/Application Support'
            safe "$folder"
            for part in LumaDeck Overrides '\(vendorDirectory)-\(filename)'; do
                folder="$folder/$part"
                directory "$folder"
            done
            /bin/mkdir "$folder/busy" || fail 'Другая операция уже идёт.'
            tmp=''
            trap 'if [ -n "$tmp" ]; then /bin/rm -f "$tmp"; fi; /bin/rmdir "$folder/busy"' EXIT
            receipt="$folder/receipt"
            saved="$folder/original"
            [ ! -L "$receipt" ] && [ ! -L "$saved" ] || fail 'Небезопасный путь к копии.'
            current=$(fingerprint "$dest")
            tmp=$(/usr/bin/mktemp "$base/.lumadeck.XXXXXXXX")
            """ + "\n"
        if let data {
            guard data.count <= 32768,
                let fields = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                fields["DisplayVendorID"] as? UInt32 == model.vendor,
                fields["DisplayProductID"] as? UInt32 == model.model
            else { throw OverrideError("Профиль не соответствует выбранному дисплею.") }
            command += """
                [ ! -e "$receipt" ] && [ ! -e "$saved" ] || fail 'Сначала восстановите предыдущую конфигурацию.'
                [ "$current" = '\(Self.digest(original))' ] || fail 'Настройки с момента проверки изменились.'
                printf '%s' '\(data.base64EncodedString())' | /usr/bin/base64 -D > "$tmp"
                /usr/bin/plutil -lint "$tmp" >/dev/null
                /bin/chmod 644 "$tmp"
                next=$(fingerprint "$tmp")
                [ "$next" = '\(Self.digest(data))' ] || fail 'Не удалось проверить новую конфигурацию.'
                if [ "$current" != '-' ]; then
                    /bin/cp -p "$dest" "$saved"
                    [ "$(fingerprint "$saved")" = "$current" ] || fail 'Не удалось проверить копию.'
                fi
                printf '%s %s\\n' "$current" "$next" > "$receipt"
                /bin/mv -f "$tmp" "$dest"
                [ "$(fingerprint "$dest")" = "$next" ] || fail 'Не удалось установить профиль.'
                """
        } else {
            command += """
                [ -f "$receipt" ] || fail 'Нет записи об установке.'
                safe "$receipt"
                read -r previous installed < "$receipt"
                [ "$current" = "$installed" ] || [ "$current" = "$previous" ] || fail 'Настройки изменило другое приложение. Файл сохранён без изменений.'
                if [ "$previous" = '-' ]; then
                    if [ "$current" = "$installed" ]; then /bin/rm -f "$dest"; fi
                else
                    [ "$(fingerprint "$saved")" = "$previous" ] || fail 'Копия повреждена.'
                    /bin/cp -p "$saved" "$tmp"
                    /bin/mv -f "$tmp" "$dest"
                fi
                [ "$(fingerprint "$dest")" = "$previous" ] || fail 'Не удалось проверить восстановление.'
                /bin/rm -f "$receipt" "$saved"
                """
        }
        return command
    }

    func source(install data: Data?, replacing original: Data?) throws -> String {
        let command = try script(install: data, replacing: original)
        let quoted = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "do shell script \"\(quoted)\" with administrator privileges"
    }

    @MainActor func authorize(install data: Data?, replacing original: Data?, device: OverrideDevice) throws {
        guard device.hardware == model else { throw DDCError.offline }
        try device.requireCurrent(modelWide: true)
        guard let script = NSAppleScript(source: try source(install: data, replacing: original)) else {
            throw OverrideError("Не удалось подготовить запрос доступа.")
        }
        var error: NSDictionary?
        script.executeAndReturnError(&error)
        if let error {
            throw OverrideError(error[NSAppleScript.errorMessage] as? String ?? "Запрос отменён или нет доступа.")
        }
    }
}
