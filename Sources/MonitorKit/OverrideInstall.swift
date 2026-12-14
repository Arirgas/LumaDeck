import LumaLanguage
import Foundation

extension NativeOverride {
    /// Shell-quote even the fixed translated messages so punctuation in
    /// either language cannot change the command.
    private static func shellMessage(_ message: String) -> String {
        "'" + message.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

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
                [ ! -L "$1" ] && [ "$(/usr/bin/stat -f %u "$1")" = 0 ] || fail \(Self.shellMessage(L10n.text("Небезопасный путь.", "Unsafe path.")))
                perm=$(/usr/bin/stat -f %Lp "$1")
                [ $((0$perm & 0022)) -eq 0 ] || fail \(Self.shellMessage(L10n.text("Путь доступен для записи другим пользователям.", "Other users can write to this path.")))
            }
            directory() {
                [ ! -L "$1" ] || fail \(Self.shellMessage(L10n.text("Ссылка вместо каталога.", "Expected a folder, but found a symbolic link.")))
                if [ ! -e "$1" ]; then /bin/mkdir -m 755 "$1"; fi
                [ -d "$1" ] || fail \(Self.shellMessage(L10n.text("Нет каталога.", "The folder is missing.")))
                safe "$1"
            }
            fingerprint() {
                if [ ! -e "$1" ]; then printf -- '-'; return; fi
                [ -f "$1" ] || fail \(Self.shellMessage(L10n.text("Нужен обычный файл.", "A regular file is required.")))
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
            [ ! -L "$dest" ] || fail \(Self.shellMessage(L10n.text("Ссылка вместо файла настроек.", "The settings file is a symbolic link.")))
            folder='/Library/Application Support'
            safe "$folder"
            for part in LumaDeck Overrides '\(vendorDirectory)-\(filename)'; do
                folder="$folder/$part"
                directory "$folder"
            done
            /bin/mkdir "$folder/busy" || fail \(Self.shellMessage(L10n.text("Другая операция уже идёт.", "Another operation is already in progress.")))
            tmp=''
            trap 'if [ -n "$tmp" ]; then /bin/rm -f "$tmp"; fi; /bin/rmdir "$folder/busy"' EXIT
            receipt="$folder/receipt"
            saved="$folder/original"
            [ ! -L "$receipt" ] && [ ! -L "$saved" ] || fail \(Self.shellMessage(L10n.text("Небезопасный путь к копии.", "The backup path is unsafe.")))
            current=$(fingerprint "$dest")
            tmp=$(/usr/bin/mktemp "$base/.lumadeck.XXXXXXXX")
            """ + "\n"
        if let data {
            guard data.count <= 32768,
                let fields = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                fields["DisplayVendorID"] as? UInt32 == model.vendor,
                fields["DisplayProductID"] as? UInt32 == model.model
            else {
                throw OverrideError(
                    L10n.text(
                        "Профиль не соответствует выбранному дисплею.",
                        "This profile doesn’t match the selected display."))
            }
            command += """
                [ ! -e "$receipt" ] && [ ! -e "$saved" ] || fail \(Self.shellMessage(L10n.text("Сначала восстановите предыдущую конфигурацию.", "Restore the previous configuration first.")))
                [ "$current" = '\(Self.digest(original))' ] || fail \(Self.shellMessage(L10n.text("Настройки с момента проверки изменились.", "The settings have changed since the last check.")))
                printf '%s' '\(data.base64EncodedString())' | /usr/bin/base64 -D > "$tmp"
                /usr/bin/plutil -lint "$tmp" >/dev/null
                /bin/chmod 644 "$tmp"
                next=$(fingerprint "$tmp")
                [ "$next" = '\(Self.digest(data))' ] || fail \(Self.shellMessage(L10n.text("Не удалось проверить новую конфигурацию.", "Couldn’t verify the new configuration.")))
                if [ "$current" != '-' ]; then
                    /bin/cp -p "$dest" "$saved"
                    [ "$(fingerprint "$saved")" = "$current" ] || fail \(Self.shellMessage(L10n.text("Не удалось проверить копию.", "Couldn’t verify the backup.")))
                fi
                printf '%s %s\\n' "$current" "$next" > "$receipt"
                /bin/mv -f "$tmp" "$dest"
                [ "$(fingerprint "$dest")" = "$next" ] || fail \(Self.shellMessage(L10n.text("Не удалось установить профиль.", "Couldn’t install the profile.")))
                """
        } else {
            command += """
                [ -f "$receipt" ] || fail \(Self.shellMessage(L10n.text("Нет записи об установке.", "No installation record was found.")))
                safe "$receipt"
                read -r previous installed < "$receipt"
                [ "$current" = "$installed" ] || [ "$current" = "$previous" ] || fail \(Self.shellMessage(L10n.text("Настройки изменило другое приложение. Файл сохранён без изменений.", "Another app changed the settings. The file was left untouched.")))
                if [ "$previous" = '-' ]; then
                    if [ "$current" = "$installed" ]; then /bin/rm -f "$dest"; fi
                else
                    [ "$(fingerprint "$saved")" = "$previous" ] || fail \(Self.shellMessage(L10n.text("Копия повреждена.", "The backup is damaged.")))
                    /bin/cp -p "$saved" "$tmp"
                    /bin/mv -f "$tmp" "$dest"
                fi
                [ "$(fingerprint "$dest")" = "$previous" ] || fail \(Self.shellMessage(L10n.text("Не удалось проверить восстановление.", "Couldn’t verify the restored configuration.")))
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
            throw OverrideError(
                L10n.text("Не удалось подготовить запрос доступа.", "Couldn’t prepare the authorization request."))
        }
        var error: NSDictionary?
        script.executeAndReturnError(&error)
        if let error {
            throw OverrideError(
                error[NSAppleScript.errorMessage] as? String
                    ?? L10n.text("Запрос отменён или нет доступа.", "The request was canceled or access was denied."))
        }
    }
}
