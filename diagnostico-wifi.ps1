# Diagnostico Wi-Fi - ejecutar en PowerShell (no requiere admin):
#   powershell -ExecutionPolicy Bypass -File .\diagnostico-wifi.ps1
# Genera reporte-wifi.txt en la misma carpeta. Solo lee informacion; no cambia nada.

$out = Join-Path $PSScriptRoot "reporte-wifi.txt"
function Sec($t) { "`n===== $t =====" | Tee-Object -FilePath $out -Append }
"Diagnostico Wi-Fi - $(Get-Date)" | Out-File $out

# 1. Enlace actual: senal, banda, canal, velocidad negociada
Sec "1. INTERFAZ WI-FI (senal, canal, banda, velocidad)"
netsh wlan show interfaces | Tee-Object -FilePath $out -Append

# 2. Redes vecinas: congestion de canales
Sec "2. REDES VECINAS POR CANAL (congestion)"
$raw = netsh wlan show networks mode=bssid
$raw | Tee-Object -FilePath $out -Append | Out-Null
$canales = ($raw | Select-String "(Canal|Channel)\s*:\s*(\d+)" | ForEach-Object { $_.Matches[0].Groups[2].Value })
$canales | Group-Object | Sort-Object { [int]$_.Name } |
  ForEach-Object { "Canal {0,-4} -> {1} AP(s)" -f $_.Name, $_.Count } | Tee-Object -FilePath $out -Append

# 3. Latencia/perdida: router vs internet (aisla Wi-Fi vs proveedor)
$gw = (Get-NetRoute -DestinationPrefix "0.0.0.0/0" | Sort-Object RouteMetric | Select-Object -First 1).NextHop
function Probar($dest, $n = 40) {
  $r = Test-Connection -ComputerName $dest -Count $n -ErrorAction SilentlyContinue
  $ok = @($r).Count
  $lat = @($r | ForEach-Object { if ($_.Latency -ne $null) { $_.Latency } else { $_.ResponseTime } })
  if ($ok -eq 0) { return "$dest : SIN RESPUESTA" }
  $avg = ($lat | Measure-Object -Average).Average
  $max = ($lat | Measure-Object -Maximum).Maximum
  $jit = 0; for ($i = 1; $i -lt $lat.Count; $i++) { $jit += [math]::Abs($lat[$i] - $lat[$i-1]) }
  if ($lat.Count -gt 1) { $jit = $jit / ($lat.Count - 1) }
  "{0,-15} perdida {1,3}%  prom {2,5:N1} ms  max {3,4} ms  jitter {4,5:N1} ms" -f $dest, [math]::Round(100*($n-$ok)/$n), $avg, $max, $jit
}
Sec "3. LATENCIA: ROUTER ($gw) vs INTERNET"
Probar $gw | Tee-Object -FilePath $out -Append
Probar "8.8.8.8" | Tee-Object -FilePath $out -Append
Probar "1.1.1.1" | Tee-Object -FilePath $out -Append

# 4. DNS
Sec "4. TIEMPO DE RESOLUCION DNS"
$dns = (Get-DnsClientServerAddress -AddressFamily IPv4 | Where-Object { $_.ServerAddresses } | Select-Object -First 1).ServerAddresses -join ", "
"Servidores DNS: $dns" | Tee-Object -FilePath $out -Append
foreach ($d in "google.com","mercadolibre.com.ar","microsoft.com") {
  Clear-DnsClientCache
  $t = Measure-Command { Resolve-DnsName $d -ErrorAction SilentlyContinue | Out-Null }
  "{0,-22} {1,6:N0} ms" -f $d, $t.TotalMilliseconds | Tee-Object -FilePath $out -Append
}

# 5. Dispositivos en la red (posibles consumidores de ancho de banda)
Sec "5. DISPOSITIVOS VISTOS EN LA RED (tabla ARP)"
$vec = Get-NetNeighbor -AddressFamily IPv4 | Where-Object { $_.State -in "Reachable","Stale","Delay","Probe" -and $_.IPAddress -notmatch "^(224|239|255)\." -and $_.LinkLayerAddress -ne "FF-FF-FF-FF-FF-FF" }
"Total: $(@($vec).Count)" | Tee-Object -FilePath $out -Append
$vec | Select-Object IPAddress, LinkLayerAddress, State | Format-Table -AutoSize | Out-String | Tee-Object -FilePath $out -Append

# 6. Consumo de red de esta PC (procesos que bajan/suben en segundo plano)
Sec "6. TRAFICO DE ESTA PC (muestra de 10 s)"
$a = Get-NetAdapterStatistics | Where-Object { $_.Name -match "Wi-?Fi|WLAN|Inal" } | Select-Object -First 1
if ($a) {
  Start-Sleep 10
  $b = Get-NetAdapterStatistics -Name $a.Name
  "Bajada: {0:N2} Mbps | Subida: {1:N2} Mbps (en reposo deberia ser ~0)" -f ((($b.ReceivedBytes-$a.ReceivedBytes)*8/10)/1MB), ((($b.SentBytes-$a.SentBytes)*8/10)/1MB) | Tee-Object -FilePath $out -Append
}

# 7. Driver y ahorro de energia del adaptador
Sec "7. DRIVER Y AHORRO DE ENERGIA"
Get-NetAdapter | Where-Object { $_.Name -match "Wi-?Fi|WLAN|Inal" } |
  Select-Object Name, InterfaceDescription, DriverVersion, DriverDate, LinkSpeed | Format-List | Out-String | Tee-Object -FilePath $out -Append
powercfg /query SCHEME_CURRENT 19cbb8fa-5279-450e-9fac-8a3d5fedd0c1 2>$null | Select-String "Indice|Index" | Tee-Object -FilePath $out -Append

"`nListo. Reporte guardado en: $out" | Write-Host -ForegroundColor Green
