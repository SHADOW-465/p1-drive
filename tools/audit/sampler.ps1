# Samples the game's memory and the PC's paging every 2 s. Read-only. Usage: sampler.ps1 <csv> <seconds>
param([string]$Out, [int]$Seconds = 300)
"time,game_working_MB,game_private_MB,pc_free_MB,pages_in_per_s,cpu_pct,disk_free_GB" | Out-File -Encoding ascii $Out
$end = (Get-Date).AddSeconds($Seconds)
while ((Get-Date) -lt $end) {
    $p = Get-Process -Name 'Godot*' -ErrorAction SilentlyContinue | Sort-Object WorkingSet64 -Descending | Select-Object -First 1
    $c = Get-Counter -Counter '\Memory\Available MBytes', '\Memory\Pages Input/sec', '\Processor(_Total)\% Processor Time' -ErrorAction SilentlyContinue
    $v = @($c.CounterSamples | ForEach-Object { [math]::Round($_.CookedValue) })
    $ws = if ($p) { [math]::Round($p.WorkingSet64 / 1MB) } else { 0 }
    $pb = if ($p) { [math]::Round($p.PrivateMemorySize64 / 1MB) } else { 0 }
    $d = [math]::Round((Get-PSDrive C).Free / 1GB, 1)
    "$((Get-Date).ToString('HH:mm:ss')),$ws,$pb,$($v[0]),$($v[1]),$($v[2]),$d" | Out-File -Append -Encoding ascii $Out
    Start-Sleep -Milliseconds 900
}
