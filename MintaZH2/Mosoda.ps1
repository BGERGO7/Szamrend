<#
.SYNOPSIS
Foglalasok kezelese es riport keszitese a kollegiumi mosodahoz.

.DESCRIPTION
Foglalas felvetele, szures nev, szoba, datum es statusz szerint, valamint
statisztikak keszitese a foglalasok.csv fajl alapjan.

.PARAMETER Path
A CSV fajl utvonala. Alapertelmezett: .\foglalasok.csv

.PARAMETER Foglalas
Uj foglalas felvetele. A hianyzo adatokat a script bekeri.

.PARAMETER Riport
Riport keszitese szemelyenkenti, idosav, program es heti bontasban.

.PARAMETER Nev
Foglalasnal a nev; lekerdezesnel nevszuro. A * es ? joker hasznalhato.

.PARAMETER Szoba
Szobaszam, 300 es 319 kozott.

.PARAMETER Datum
A foglalas napja.

.PARAMETER Idosav
A foglalas idosavja.

.PARAMETER Program
A mosoprogram neve.

.PARAMETER Tol
Szures ettol a naptol, bezarolag.

.PARAMETER Ig
Szures eddig a napig, bezarolag.

.PARAMETER Statusz
Statuszszuro: foglalt, lezajlott, lemondva vagy elmaradt.

.PARAMETER Resz
CSV riportnal a mentendo bontas: Szemely, Idosav, Program vagy Heti.

.PARAMETER Formatum
Riportformatum: csv, json vagy szoveg.

.PARAMETER Kimenet
A riport cel-fajlja. Alapertek: riport.csv vagy riport.json.

.EXAMPLE
.\Mosoda.ps1 -Path foglalasok.csv -Nev Kata | Format-Table
Kata foglalasainak listazasa.

.EXAMPLE
.\Mosoda.ps1 -Foglalas -Nev Bence -Szoba 305 -Datum 2026-12-20 -Idosav 18:00 -Program gyors30
Foglalas felvetele kerdesek nelkul.

.EXAMPLE
.\Mosoda.ps1 -Path foglalasok.csv -Riport -Formatum json -Kimenet riport.json
A teljes riport mentese JSON fajlba.
#>
[CmdletBinding()]
param(
    [string]$Path = '.\foglalasok.csv',
    [switch]$Foglalas,
    [switch]$Riport,
    [string]$Nev,
    [int]$Szoba,
    [datetime]$Datum,
    [string]$Idosav,
    [string]$Program,
    [datetime]$Tol,
    [datetime]$Ig,
    [ValidateSet('foglalt', 'lezajlott', 'lemondva', 'elmaradt')]
    [string]$Statusz,
    [ValidateSet('Szemely', 'Idosav', 'Program', 'Heti')]
    [string]$Resz = 'Szemely',
    [ValidateSet('csv', 'json', 'szoveg')]
    [string]$Formatum,
    [string]$Kimenet
)

$script:Osszes = 0
$script:Feldolgozott = 0
$script:Kihagyott = 0
$script:BetoltesiHiba = $false
$Megadott = $PSBoundParameters

$Oszlopok = 'azonosito', 'nev', 'szoba', 'datum', 'idosav', 'program', 'statusz'
$Savok = '08:00', '10:00', '12:00', '14:00', '16:00', '18:00', '20:00', '22:00'
$Programok = 'pamut60', 'gyors30', 'kimelo', 'mosszariz', 'gyapju'
$Statuszok = 'foglalt', 'lezajlott', 'lemondva', 'elmaradt'

function Read-Foglalasok {
    param([string]$Fajl)

    if (-not (Test-Path -LiteralPath $Fajl -PathType Leaf)) {
        Write-Warning "A fajl nem talalhato: $Fajl"
        $script:BetoltesiHiba = $true
        return
    }

    try {
        $bytes = [IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $Fajl -ErrorAction Stop).ProviderPath)
        try {
            $utf8 = [Text.UTF8Encoding]::new($false, $true)
            $text = $utf8.GetString($bytes)
        }
        catch {
            Write-Warning 'A fajl nem UTF-8 kodolasu; megprobalom Windows-1250-kent beolvasni.'
            try {
                $encoding = [Text.Encoding]::GetEncoding(1250)
            }
            catch {
                $encoding = [Text.Encoding]::Latin1
            }
            $text = $encoding.GetString($bytes)
        }
    }
    catch {
        Write-Warning "A fajl nem olvashato: $($_.Exception.Message)"
        $script:BetoltesiHiba = $true
        return
    }

    $text = $text.TrimStart([char]0xFEFF)
    if ([string]::IsNullOrWhiteSpace($text)) {
        Write-Warning 'A fajl ures.'
        $script:BetoltesiHiba = $true
        return
    }

    $fejlec = (($text -split "\r?\n")[0] -split ',') |
        ForEach-Object { $_.Trim().Trim('"') }
    $hianyzo = @($Oszlopok | Where-Object { $_ -notin $fejlec })
    if ($hianyzo.Count -gt 0) {
        Write-Warning ('Hianyzo oszlop(ok): ' + ($hianyzo -join ', '))
        $script:BetoltesiHiba = $true
        return
    }

    try {
        $sorok = @($text | ConvertFrom-Csv -ErrorAction Stop)
    }
    catch {
        Write-Warning "A CSV nem ertelmezheto: $($_.Exception.Message)"
        $script:BetoltesiHiba = $true
        return
    }

    $eredmeny = [Collections.Generic.List[object]]::new()
    $sorszam = 1
    foreach ($sor in $sorok) {
        $sorszam++
        $script:Osszes++
        try {
            foreach ($oszlop in $Oszlopok) {
                if ([string]::IsNullOrWhiteSpace([string]$sor.$oszlop)) {
                    throw "ures mezo: $oszlop"
                }
            }

            $datumErtek = [datetime]::MinValue
            $datumJo = [datetime]::TryParseExact(
                $sor.datum.Trim(),
                'yyyy-MM-dd',
                [Globalization.CultureInfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::None,
                [ref]$datumErtek
            )
            if (-not $datumJo) { throw "hibas datum: '$($sor.datum)'" }

            $szobaErtek = 0
            if (-not [int]::TryParse($sor.szoba.Trim(), [ref]$szobaErtek)) {
                throw "hibas szobaszam: '$($sor.szoba)'"
            }
            if ($sor.statusz.Trim().ToLower() -notin $Statuszok) {
                throw "ismeretlen statusz: '$($sor.statusz)'"
            }

            $eredmeny.Add([pscustomobject]@{
                Azonosito = $sor.azonosito.Trim()
                Nev       = $sor.nev.Trim()
                Szoba     = $szobaErtek
                Datum     = $datumErtek
                Idosav    = $sor.idosav.Trim()
                Program   = $sor.program.Trim()
                Statusz   = $sor.statusz.Trim().ToLower()
            })
            $script:Feldolgozott++
        }
        catch {
            $script:Kihagyott++
            Write-Warning "$sorszam. sor kihagyva: $($_.Exception.Message)"
        }
    }

    return $eredmeny.ToArray()
}

function Write-Osszefoglalo {
    Write-Host ('Osszefoglalo: {0} sor, feldolgozva {1}, kihagyva {2}' -f
        $script:Osszes, $script:Feldolgozott, $script:Kihagyott)
}

function Test-Nev {
    param($Ertek)
    $nevErtek = ([string]$Ertek).Trim()
    if ($nevErtek.Length -eq 0) {
        return [pscustomobject]@{ Jo = $false; Ertek = $null; Hiba = 'A nev nem lehet ures.' }
    }
    return [pscustomobject]@{ Jo = $true; Ertek = $nevErtek; Hiba = '' }
}

function Test-Szoba {
    param($Ertek)
    $szobaErtek = 0
    if (-not [int]::TryParse([string]$Ertek, [ref]$szobaErtek) -or
        $szobaErtek -lt 300 -or $szobaErtek -gt 319) {
        return [pscustomobject]@{ Jo = $false; Ertek = $null; Hiba = 'A szoba 300 es 319 kozotti egesz szam legyen.' }
    }
    return [pscustomobject]@{ Jo = $true; Ertek = $szobaErtek; Hiba = '' }
}

function Test-Datum {
    param($Ertek)
    $datumErtek = [datetime]::MinValue
    if ($Ertek -is [datetime]) {
        $datumErtek = $Ertek
    }
    else {
        $formatumok = 'yyyy-MM-dd', 'yyyy.MM.dd', 'yyyy.MM.dd.'
        $siker = [datetime]::TryParseExact(
            ([string]$Ertek).Trim(),
            $formatumok,
            [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::None,
            [ref]$datumErtek
        )
        if (-not $siker) {
            return [pscustomobject]@{ Jo = $false; Ertek = $null; Hiba = 'Hibas datum. Pelda: 2026-12-20.' }
        }
    }

    if ($datumErtek.Date -lt (Get-Date).Date) {
        return [pscustomobject]@{ Jo = $false; Ertek = $null; Hiba = 'A datum nem lehet multbeli.' }
    }
    return [pscustomobject]@{ Jo = $true; Ertek = $datumErtek.Date; Hiba = '' }
}

function Test-Idosav {
    param($Ertek)
    $savErtek = ([string]$Ertek).Trim()
    if ($savErtek -notin $Savok) {
        return [pscustomobject]@{ Jo = $false; Ertek = $null; Hiba = ('Engedelyezett savok: ' + ($Savok -join ', ')) }
    }
    return [pscustomobject]@{ Jo = $true; Ertek = $savErtek; Hiba = '' }
}

function Test-Program {
    param($Ertek)
    $programErtek = ([string]$Ertek).Trim().ToLower()
    if ($programErtek -notin $Programok) {
        return [pscustomobject]@{ Jo = $false; Ertek = $null; Hiba = ('Programok: ' + ($Programok -join ', ')) }
    }
    return [pscustomobject]@{ Jo = $true; Ertek = $programErtek; Hiba = '' }
}

function Get-InputValue {
    param(
        [bool]$Megadva,
        $Ertek,
        [scriptblock]$Ellenorzes,
        [string]$Kerdes,
        [bool]$Kerdezhet
    )

    if ($Megadva) {
        $eredmeny = & $Ellenorzes $Ertek
        if ($eredmeny.Jo) { return $eredmeny.Ertek }
        if (-not $Kerdezhet) {
            Write-Warning $eredmeny.Hiba
            return $null
        }
        Write-Warning $eredmeny.Hiba
    }

    while ($true) {
        $eredmeny = & $Ellenorzes (Read-Host $Kerdes)
        if ($eredmeny.Jo) { return $eredmeny.Ertek }
        Write-Warning $eredmeny.Hiba
    }
}

function Get-SzabadSavok {
    param($Foglalasok, [datetime]$Nap)
    $foglaltSavok = @($Foglalasok |
        Where-Object { $_.Datum.Date -eq $Nap.Date -and $_.Statusz -notin 'lemondva', 'elmaradt' } |
        ForEach-Object { $_.Idosav })
    return @($Savok | Where-Object { $_ -notin $foglaltSavok })
}

function Add-Foglalas {
    $vanFajl = Test-Path -LiteralPath $Path -PathType Leaf
    if ($vanFajl) {
        $foglalasok = @(Read-Foglalasok $Path)
        if ($script:BetoltesiHiba) { return }
    }
    else {
        $foglalasok = @()
    }

    $kotelezo = 'Nev', 'Szoba', 'Datum', 'Idosav', 'Program'
    $kerdezhet = [bool](@($kotelezo | Where-Object { -not $Megadott.ContainsKey($_) }).Count)

    $nevErtek = Get-InputValue $Megadott.ContainsKey('Nev') $Nev { param($v) Test-Nev $v } 'Nev' $kerdezhet
    if ($null -eq $nevErtek) { return }
    $szobaErtek = Get-InputValue $Megadott.ContainsKey('Szoba') $Szoba { param($v) Test-Szoba $v } 'Szoba (300-319)' $kerdezhet
    if ($null -eq $szobaErtek) { return }
    $datumErtek = Get-InputValue $Megadott.ContainsKey('Datum') $Datum { param($v) Test-Datum $v } 'Datum (yyyy-MM-dd)' $kerdezhet
    if ($null -eq $datumErtek) { return }
    $programErtek = Get-InputValue $Megadott.ContainsKey('Program') $Program { param($v) Test-Program $v } 'Program' $kerdezhet
    if ($null -eq $programErtek) { return }

    $savMegadva = $Megadott.ContainsKey('Idosav')
    while ($true) {
        $savErtek = Get-InputValue $savMegadva $Idosav { param($v) Test-Idosav $v } 'Idosav (pl. 18:00)' $kerdezhet
        if ($null -eq $savErtek) { return }

        $utkozes = @($foglalasok | Where-Object {
            $_.Datum.Date -eq $datumErtek.Date -and
            $_.Idosav -eq $savErtek -and
            $_.Statusz -notin 'lemondva', 'elmaradt'
        })
        if ($utkozes.Count -eq 0) { break }

        $szabad = @(Get-SzabadSavok $foglalasok $datumErtek)
        if ($szabad.Count -gt 0) {
            Write-Warning ('Ez az idosav foglalt. Szabad savok: ' + ($szabad -join ', '))
        }
        else {
            Write-Warning 'Ez az idosav foglalt, ezen a napon nincs szabad sav.'
        }

        if (-not $kerdezhet) { return }
        $savMegadva = $false
    }

    $maxAzonosito = 0
    foreach ($foglalas in $foglalasok) {
        if ($foglalas.Azonosito -match '^F-(\d+)$' -and [int]$Matches[1] -gt $maxAzonosito) {
            $maxAzonosito = [int]$Matches[1]
        }
    }

    $ujFoglalas = [pscustomobject][ordered]@{
        azonosito = 'F-{0:d4}' -f ($maxAzonosito + 1)
        nev       = $nevErtek
        szoba     = $szobaErtek
        datum     = $datumErtek.ToString('yyyy-MM-dd')
        idosav    = $savErtek
        program   = $programErtek
        statusz   = 'foglalt'
    }

    try {
        $ujFoglalas | Export-Csv -LiteralPath $Path -Append -NoTypeInformation -Encoding UTF8 -ErrorAction Stop
    }
    catch {
        Write-Warning "A foglalas mentese nem sikerult: $($_.Exception.Message)"
        return
    }

    Write-Host "Foglalas rogzitve: $($ujFoglalas.azonosito)"
    $ujFoglalas
}

function New-Riport {
    param($Foglalasok, [string]$Bontas)

    switch ($Bontas) {
        'Szemely' {
            $Foglalasok | Group-Object Nev | ForEach-Object {
                $szemelyFoglalasai = @($_.Group)
                $lemondva = @($szemelyFoglalasai | Where-Object Statusz -eq 'lemondva').Count
                [pscustomobject]@{
                    Nev            = $_.Name
                    Darab          = $szemelyFoglalasai.Count
                    Lezajlott      = @($szemelyFoglalasai | Where-Object Statusz -eq 'lezajlott').Count
                    Lemondva       = $lemondva
                    Elmaradt       = @($szemelyFoglalasai | Where-Object Statusz -eq 'elmaradt').Count
                    LemondasiArany = [math]::Round(100 * $lemondva / $szemelyFoglalasai.Count, 1)
                }
            } | Sort-Object @{ Expression = 'Darab'; Descending = $true }, Nev
        }
        'Idosav' {
            $Foglalasok | Group-Object Idosav | ForEach-Object {
                [pscustomobject]@{ Idosav = $_.Name; Darab = $_.Count }
            } | Sort-Object @{ Expression = 'Darab'; Descending = $true }, Idosav
        }
        'Program' {
            $Foglalasok | Group-Object Program | ForEach-Object {
                [pscustomobject]@{ Program = $_.Name; Darab = $_.Count }
            } | Sort-Object @{ Expression = 'Darab'; Descending = $true }, Program
        }
        'Heti' {
            $Foglalasok | Group-Object {
                $_.Datum.Date.AddDays(-(([int]$_.Datum.DayOfWeek + 6) % 7)).ToString('yyyy-MM-dd')
            } | ForEach-Object {
                [pscustomobject]@{ HetKezdete = $_.Name; Darab = $_.Count }
            } | Sort-Object HetKezdete
        }
    }
}

function Save-Riport {
    param($Foglalasok)

    $riport = [ordered]@{
        Szemely = @(New-Riport $Foglalasok 'Szemely')
        Idosav  = @(New-Riport $Foglalasok 'Idosav')
        Program = @(New-Riport $Foglalasok 'Program')
        Heti    = @(New-Riport $Foglalasok 'Heti')
    }

    if ($Formatum -eq 'csv') {
        $cel = if ($Kimenet) { $Kimenet } else { 'riport.csv' }
        $riport[$Resz] | Export-Csv -LiteralPath $cel -NoTypeInformation -Encoding UTF8 -ErrorAction Stop
    }
    elseif ($Formatum -eq 'json') {
        $cel = if ($Kimenet) { $Kimenet } else { 'riport.json' }
        $riport | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $cel -Encoding UTF8 -ErrorAction Stop
    }
    else {
        $sorok = foreach ($resz in 'Szemely', 'Idosav', 'Program', 'Heti') {
            "== $resz =="
            ($riport[$resz] | Format-Table -AutoSize | Out-String).TrimEnd()
            ''
        }
        $szoveg = $sorok -join [Environment]::NewLine
        if ($Kimenet) {
            $cel = $Kimenet
            Set-Content -LiteralPath $cel -Value $szoveg -Encoding UTF8 -ErrorAction Stop
        }
        else {
            Write-Host $szoveg
        }
    }

    if ($Formatum -in 'csv', 'json' -or $Kimenet) {
        Write-Host "Riport mentve: $cel"
    }
}

if ($Foglalas -and $Riport) {
    Write-Warning 'A -Foglalas es a -Riport nem hasznalhato egyszerre.'
    return
}

if ($Foglalas) {
    Add-Foglalas
    Write-Osszefoglalo
    return
}

if ($PSBoundParameters.ContainsKey('Tol') -and
    $PSBoundParameters.ContainsKey('Ig') -and $Tol.Date -gt $Ig.Date) {
    Write-Warning 'A -Tol datum nem lehet kesobbi, mint az -Ig.'
    return
}

$foglalasok = @(Read-Foglalasok $Path)
if ($script:BetoltesiHiba) {
    Write-Osszefoglalo
    return
}

$talalatok = @($foglalasok)
if ($PSBoundParameters.ContainsKey('Nev')) {
    $talalatok = @($talalatok | Where-Object { $_.Nev -like $Nev })
}
if ($PSBoundParameters.ContainsKey('Szoba')) {
    $talalatok = @($talalatok | Where-Object { $_.Szoba -eq $Szoba })
}
if ($PSBoundParameters.ContainsKey('Tol')) {
    $talalatok = @($talalatok | Where-Object { $_.Datum.Date -ge $Tol.Date })
}
if ($PSBoundParameters.ContainsKey('Ig')) {
    $talalatok = @($talalatok | Where-Object { $_.Datum.Date -le $Ig.Date })
}
if ($PSBoundParameters.ContainsKey('Statusz')) {
    $talalatok = @($talalatok | Where-Object { $_.Statusz -eq $Statusz })
}

$vanSzuro = $PSBoundParameters.ContainsKey('Nev') -or
    $PSBoundParameters.ContainsKey('Szoba') -or
    $PSBoundParameters.ContainsKey('Tol') -or
    $PSBoundParameters.ContainsKey('Ig') -or
    $PSBoundParameters.ContainsKey('Statusz')

if ($Riport -or -not $vanSzuro -or $Formatum) {
    try {
        if ($Formatum) {
            Save-Riport $talalatok
        }
        elseif ($Riport) {
            foreach ($resz in 'Szemely', 'Idosav', 'Program', 'Heti') {
                Write-Host "`n$resz"
                New-Riport $talalatok $resz | Format-Table -AutoSize
            }
        }
        else {
            New-Riport $talalatok 'Szemely'
        }
    }
    catch {
        Write-Warning "A riport keszitese nem sikerult: $($_.Exception.Message)"
    }
}
else {
    $talalatok | Sort-Object Datum, Idosav
    if ($talalatok.Count -eq 0) { Write-Warning 'Nincs talalat.' }
}

Write-Osszefoglalo
