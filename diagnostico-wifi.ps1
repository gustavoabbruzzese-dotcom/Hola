# Diagnostico de red v2 - ejecutar en PowerShell (no requiere admin):
#   powershell -ExecutionPolicy Bypass -File .\diagnostico-wifi.ps1
# Genera reporte-wifi.txt en la misma carpeta. Solo lee informacion; no cambia nada.
# Dura ~2 minutos. Muestra el avance en pantalla: no cerrar la ventana hasta ver "Listo".

$ErrorActionPreference = "Continue"
$out = Join-Path $PSScriptRoot "reporte-wifi.txt"
function Log($t) { $t | Out-String -Width 200 | Out-File $out -Append -Encoding utf8 }
function Sec($t) { Write-Host ">> $t" -ForegroundColor Cyan; Log "`n===== $t =====" }
function Paso($nombre, [scriptblock]$bloque) {
  Sec $nombre
  try { & $bloque } catch { Log "ERROR en esta seccion: $($_.Exception.Message)" }
}
"Diagnostico de red v2 - $(Get-Date) - PowerShell $($PSVersionTable.PSVersion)" | Out-File $out -Encoding utf8

# Adaptador activo = el que tiene la ruta por defecto
$ruta = Get-NetRoute -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue | Sort-Object RouteMetric | Select-Object -First 1
$gw = $ruta.NextHop
$ad = Get-NetAdapter -InterfaceIndex $ruta.InterfaceIndex -ErrorAction SilentlyContinue
$esWifi = $ad.PhysicalMediaType -match "802\.11|Native 802.11" -or $ad.InterfaceDescription -match "Wi-?Fi|Wireless|WLAN|Inal"

Paso "0. CONEXION ACTIVA" {
  Log ("Adaptador: {0} | {1} | Velocidad: {2} | Tipo: {3}" -f $ad.Name, $ad.InterfaceDescription, $ad.LinkSpeed, $(if ($esWifi) { "WI-FI" } else { "CABLE (Ethernet)" }))
  Log "Router (puerta de enlace): $gw"
  Log (Get-NetAdapter | Select-Object Name, InterfaceDescription, Status, LinkSpeed | Format-Table -AutoSize)
  if (-not $esWifi) { Log "ATENCION: esta PC sale a internet por CABLE. Para medir el Wi-Fi, desconectar el cable y conectarse al Wi-Fi." }
}

Paso "1. INTERFAZ WI-FI (senal, canal, banda, velocidad)" {
  $svc = Get-Service wlansvc -ErrorAction SilentlyContinue
  if (-not $svc -or $svc.Status -ne "Running") { Log "Servicio Wi-Fi (wlansvc) no activo: esta PC no esta usando Wi-Fi o no tiene placa Wi-Fi."; return }
  Log (netsh wlan show interfaces)
}

Paso "2. REDES VECINAS POR CANAL (congestion)" {
  if ((Get-Service wlansvc -ErrorAction SilentlyContinue).Status -ne "Running") { Log "Omitido (sin Wi-Fi)."; return }
  $raw = netsh wlan show networks mode=bssid
  Log $raw
  ($raw | Select-String "(Canal|Channel)\s*:\s*(\d+)" | ForEach-Object { $_.Matches[0].Groups[2].Value }) |
    Group-Object | Sort-Object { [int]$_.Name } | ForEach-Object { Log ("Canal {0,-4} -> {1} AP(s)" -f $_.Name, $_.Count) }
}

# ping.exe con timeout de 1 s por paquete: nunca se cuelga (max ~25 s por destino)
function Probar($dest, $n = 20) {
  Write-Host "   midiendo $dest ..."
  $txt = ping.exe -n $n -w 1000 $dest
  $lat = @($txt | Select-String "[=<](\d+)\s?ms\s+TTL" | ForEach-Object { [int]$_.Matches[0].Groups[1].Value })
  if ($lat.Count -eq 0) { return "{0,-15} SIN RESPUESTA (100% perdida o ICMP bloqueado)" -f $dest }
  $avg = ($lat | Measure-Object -Average).Average; $max = ($lat | Measure-Object -Maximum).Maximum
  $jit = 0; for ($i = 1; $i -lt $lat.Count; $i++) { $jit += [math]::Abs($lat[$i] - $lat[$i-1]) }
  if ($lat.Count -gt 1) { $jit = $jit / ($lat.Count - 1) }
  "{0,-15} perdida {1,3}%  prom {2,5:N1} ms  max {3,4} ms  jitter {4,5:N1} ms" -f $dest, [math]::Round(100*($n-$lat.Count)/$n), $avg, $max, $jit
}
Paso "3. LATENCIA: ROUTER ($gw) vs INTERNET" {
  foreach ($d in $gw, "8.8.8.8", "1.1.1.1", "google.com") { Log (Probar $d) }
}

Paso "4. TIEMPO DE RESOLUCION DNS" {
  $dns = (Get-DnsClientServerAddress -AddressFamily IPv4 -InterfaceIndex $ruta.InterfaceIndex).ServerAddresses -join ", "
  Log "Servidores DNS: $dns"
  foreach ($d in "google.com", "mercadolibre.com.ar", "microsoft.com") {
    Clear-DnsClientCache
    $t = Measure-Command { Resolve-DnsName $d -ErrorAction SilentlyContinue | Out-Null }
    Log ("{0,-22} {1,6:N0} ms" -f $d, $t.TotalMilliseconds)
  }
}

Paso "5. VELOCIDAD DE DESCARGA APROXIMADA (25 MB)" {
  Write-Host "   descargando archivo de prueba..."
  $tmp = Join-Path $env:TEMP "prueba-vel.bin"
  $t = Measure-Command { Invoke-WebRequest "https://speed.cloudflare.com/__down?bytes=25000000" -OutFile $tmp -UseBasicParsing -TimeoutSec 60 }
  $mb = (Get-Item $tmp).Length / 1MB; Remove-Item $tmp -ErrorAction SilentlyContinue
  Log ("{0:N1} MB en {1:N1} s = {2:N1} Mbps" -f $mb, $t.TotalSeconds, ($mb * 8 * 1.048576 / $t.TotalSeconds))
}

Paso "6. DISPOSITIVOS VISTOS EN LA RED (tabla ARP)" {
  $vec = Get-NetNeighbor -AddressFamily IPv4 | Where-Object { $_.State -in "Reachable","Stale","Delay","Probe" -and $_.IPAddress -notmatch "^(224|239|255)\." -and $_.LinkLayerAddress -ne "FF-FF-FF-FF-FF-FF" }
  Log "Total: $(@($vec).Count)"
  Log ($vec | Select-Object IPAddress, LinkLayerAddress, State | Format-Table -AutoSize)
}

Paso "7. TRAFICO DE ESTA PC EN REPOSO (muestra de 10 s)" {
  Write-Host "   midiendo 10 s, no usar la PC..."
  $a = Get-NetAdapterStatistics -Name $ad.Name; Start-Sleep 10; $b = Get-NetAdapterStatistics -Name $ad.Name
  Log ("Bajada: {0:N2} Mbps | Subida: {1:N2} Mbps (en reposo deberia ser ~0)" -f ((($b.ReceivedBytes-$a.ReceivedBytes)*8/10)/1e6), ((($b.SentBytes-$a.SentBytes)*8/10)/1e6))
}

Paso "8. DRIVER DEL ADAPTADOR ACTIVO" {
  Log ($ad | Select-Object Name, InterfaceDescription, DriverVersion, DriverDate, LinkSpeed | Format-List)
}

Write-Host "`nListo. Reporte guardado en: $out" -ForegroundColor Green
