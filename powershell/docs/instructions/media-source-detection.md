# `Get-MediaSource` Detection Patterns

Always check both the object-form and string-form of the `Software` field — CapCut/TikTok JSON arrives as either a parsed hashtable or a raw JSON string depending on whether `Expand-MetadataJsonStrings` has run.

## Covered sources

| Source | Detection method |
|---|---|
| Apple | Standard EXIF Software/Make fields |
| Instagram | Software field |
| CapCut | Software field (object or raw JSON string) |
| TikTok | Software field (including `transType`-only exports with no `TEEditor`/`publicMode`) |
| Facebook | `Software == 'Facebook'` |
| Chime | Filename prefix `cm-chat-media-` |
| Snapchat | Protobuf base64, match `Snapchat/` anywhere in decoded string — newer versions 13.50+ use a length-prefix wrapper |
| Ring | Software field |
| ScreenRecording | Detected via filename/metadata pattern |
| Screenshot | Detected via filename/metadata pattern |

## Notes

- Validate new detections against the SampleSet batch before committing.
- Never add ad-hoc `if ($meta.Software -eq '...')` checks outside `Get-MediaSource`.
- New sources go in `Get-MediaSource`; new filename prefixes go in `Get-MediaFilePrefix`.
