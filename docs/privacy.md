# Piduono 隐私说明 · Privacy

[简体中文](#中文隐私说明) · [English](#english-privacy-notice) · [使用帮助 / Support](support.md)

## 中文隐私说明

Piduono 无需注册。转谱、练习评分、演奏回放和文件生成都在设备上完成。应用不会自动向 Piduono 或第三方服务器上传你的音频、曲谱、演奏记录或使用情况。应用不含广告、跨应用追踪、第三方分析或崩溃上报组件。

### 应用在本机处理哪些数据？

| 操作 | 本机处理和保存的内容 |
| --- | --- |
| 导入音频 | 你通过系统文件选择器选取音频。为了试听和解码，应用会将所选的整个文件复制到临时目录，再分析你选定的片段。开启人声分离会在设备上临时生成选段的人声音轨，供识谱与试听。人声不会保存到曲谱。曲名默认来自文件名，保存前可以更改。 |
| 保存曲谱 | 曲谱包含曲名、调性、速度、拍号、音符、时值、存疑标记等，可能包含音符在原文件中的时间位置。保存的谱子不含原始音频。 |
| 跟练与自由录制 | 跟练时或在自由弹奏中点「录制」后，应用记录屏幕琴键和延音踏板的操作时间、音色、曲名、演奏日期及可用的练习报告。应用不使用麦克风录制人声或环境声音。 |
| 练习偏好和计时 | 应用保存上次曲名、练习位置、各曲音色和轻触反馈偏好。它使用系统计时信息计算节拍和演奏间隔，并根据当前音频输出类型提示可能存在的延迟。 |

### 保存多久？如何删除？

应用将已保存的曲谱和演奏记录保留在本机，供下次练习和回听。在「曲库」的「我的曲谱」中左滑可删除保存的曲谱。在「我的演奏」中左滑可删除演奏记录。删除其中一项不会同时清除另一项。曲名可能仍保留在上次练习或音色偏好中。删除应用及其数据可移除本机应用容器中的剩余记录。请先另存需要保留的演奏。

导入页面关闭且播放器和分析任务释放临时副本时，应用会尝试删除该副本和临时人声音轨。异常退出或清理失败时可能有残留。生成的导出文件也会暂存在设备上，系统可能清理临时目录。请主动将需要保留的文件存到选定位置。

### 哪些操作可能让数据离开设备？

- **存储与分享。** 你选择导出时，应用会在本机生成 M4A、WAV 或 MIDI 文件。文件名可能包含曲名。你通过系统分享面板选定的应用、服务或接收人可以获得该文件。已经发出或另存的副本不随应用内记录一起删除。
- **文件服务、备份与诊断。** 系统或你选择的文件提供方可能下载或同步文件。设备备份可能包含应用数据。操作系统也可能按你的设置处理诊断和崩溃信息。上述行为取决于相应的系统和服务设置，Piduono 没有自己的云端同步或崩溃上报服务。
- **主动反馈。** 在 GitHub 提交的问题、账号名称和附件可能公开显示。请不要发布私人音频、个人联系方式或含敏感内容的截图。GitHub 按其[隐私声明](https://docs.github.com/site-policy/privacy-policies/github-general-privacy-statement)处理你在该网站提交的信息。

### 联系 Piduono

如有隐私问题，可在 [Piduono 的 GitHub Issues](https://github.com/hankdab/Piduono/issues) 中提出不含个人信息的一般性问题。应用没有供 Piduono 远程查看或删除本机练习记录的接口。操作帮助请参阅[使用帮助](support.md)。

## English privacy notice

Piduono works without an account. Transcription, practice scoring, playback and file creation run on your device. The app does not automatically send your audio, scores, performances or usage data to Piduono or third-party servers. It contains no ads, cross-app tracking, third-party analytics or crash reporting components.

### What does the app process on your device?

| Activity | Data used or stored locally |
| --- | --- |
| Importing audio | You choose audio in the system file picker. For playback and decoding, the app copies the entire selected file to temporary storage and analyzes the range you select. Optional vocal separation creates a temporary vocal track of the selected range for analysis and playback. It is excluded from saved scores. The suggested title comes from the filename. You can change it before saving. |
| Saving a score | A score includes its title, key, tempo, meter, notes, durations and uncertainty flags. It may include note positions in the source file. The score does not contain the original audio. |
| Practicing or recording | During guided practice or after you start recording in free play, the app stores timed on-screen key and pedal events, sounds selected, title, date and any available practice report. It does not use the microphone to record your voice or surroundings. |
| Preferences and timing | The app remembers the last title, practice position, sound choices by title and haptic preference. It uses system timing information to measure beats and performance intervals. It checks the current audio output type to warn of possible delay. |

### How long is data kept and how can I remove it?

Scores and takes stay on the device for practice and playback. Swipe left on a saved score under 我的曲谱 in 曲库 or a take in 我的演奏 to delete it. Deleting one does not remove the other. A title may remain in recent practice or sound preferences. Deleting the app and its data removes remaining items in its local container. Save any performances you want to keep first.

After you leave the import screen and the player and analysis tasks release the temporary copy, the app tries to remove it and any temporary vocal track. A crash or cleanup failure may leave a copy behind. Generated exports also use temporary storage, which the system may clear. Save files you want to keep to a location you choose.

### When might information leave the device?

- **Saving and sharing.** Piduono generates M4A, WAV or MIDI files on your device. A filename may contain the title. The app, service or recipient you select in the system share sheet can receive the file. Deleting a take does not delete previously shared or saved copies.
- **File services, backups and diagnostics.** The system or your file provider may download or sync files. Device backups may include app data. The operating system may handle diagnostic and crash information according to your settings. These activities depend on the relevant system and service settings. Piduono does not run its own cloud sync or crash reporting service.
- **Voluntary feedback.** Issues, usernames and attachments submitted on GitHub may be public. Do not post private audio, personal contact details or screenshots with sensitive information. GitHub handles information submitted on its site under its [privacy statement](https://docs.github.com/site-policy/privacy-policies/github-general-privacy-statement).

### Contact Piduono

For general privacy questions, use [Piduono on GitHub Issues](https://github.com/hankdab/Piduono/issues) without posting personal information. Piduono has no remote access to view or delete your local practice records. See [Support](support.md) for instructions.
