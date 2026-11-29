# Synthesize a 16 kHz mono wav with the Windows speech engine, for tests.
#   powershell -ExecutionPolicy Bypass -File tests/make_tts.ps1 -Text "jarvis clip that" -Out tests\tts.wav
param(
    [string]$Text = "jarvis clip that",
    [string]$Out = "tests\tts.wav",
    [string]$Voice = "Microsoft Zira Desktop"
)

Add-Type -AssemblyName System.Speech
$outPath = [System.IO.Path]::GetFullPath($Out)
$format = New-Object System.Speech.AudioFormat.SpeechAudioFormatInfo(
    16000,
    [System.Speech.AudioFormat.AudioBitsPerSample]::Sixteen,
    [System.Speech.AudioFormat.AudioChannel]::Mono
)
$synth = New-Object System.Speech.Synthesis.SpeechSynthesizer
try {
    if ($Voice) { $synth.SelectVoice($Voice) }
    $synth.SetOutputToWaveFile($outPath, $format)
    $synth.Speak($Text)
}
finally {
    $synth.Dispose()
}
Write-Output "wrote $outPath"
