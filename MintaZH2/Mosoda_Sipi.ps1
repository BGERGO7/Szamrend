<#
.SYNOPSIS
Mosoda foglalási rendszer: foglalás, lekérdezés, riport és heti naptár egy CSV fájlra.

.DESCRIPTION
A foglalasok.csv fájlt kezeli (azonosito,nev,szoba,datum,idosav,program,statusz).
Módok:
  -Foglalas  új foglalás (hiányzó adatot bekér, hibásnál újrakérdez, ütközést jelez)
  -Riport    összesítések (-Formatum csv|json|szoveg, -Kimenet fájlba menti)
  -Naptar    heti naptárnézet szövegesen (a hét a -Tol dátumra esik, alap: ma)
  (egyik sem) lekérdezés: -Nev -Szoba -Tol -Ig -Statusz szűrők, objektumokat ad vissza.
Beolvasáskor a hibás sorokat kihagyja, kiírja miért, a végén összegez.
Pluszok: -WhatIf, pipeline-ból érkező -Nev, színes naptár.

.EXAMPLE
.\Mosoda.ps1 -Path foglalasok.csv -Nev Kata -Tol 2026-03-01 -Ig 2026-03-31 | Format-Table
Kata összes foglalása márciusban, objektumként.

.EXAMPLE
.\Mosoda.ps1 -Path foglalasok.csv -Foglalas -Nev Peti -Szoba 305 -Datum 2027-01-15 -Idosav 18:00 -Program pamut60 -NemInteraktiv
Foglalás kérdezés nélkül; ütközésnél vagy hibás adatnál hibával leáll.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$Path = 'foglalasok.csv',

    [switch]$Foglalas,

    [Parameter(ValueFromPipeline = $true)]
    [string[]]$Nev,

    [string]$Szoba,
    [string]$Datum,
    [string]$Idosav,
    [string]$Program,
    [switch]$NemInteraktiv,

    [datetime]$Tol,
    [datetime]$Ig,
    [string]$Statusz,

    [switch]$Riport,
    [ValidateSet('csv', 'json', 'szoveg')]
    [string]$Formatum = 'szoveg',
    [string]$Kimenet,

    [switch]$Naptar
)

begin {
    $engedettSavok = '08:00', '10:00', '12:00', '14:00', '16:00', '18:00', '20:00', '22:00'
    $programok = 'pamut60', 'gyors30', 'kimelo', 'mosszariz', 'gyapju'
    $statuszok = 'lezajlott', 'lemondva', 'elmaradt', 'aktiv'
    $nevLista = @()
    $script:feldolgozott = 0
    $script:kihagyott = 0

    # ---------- validátorok: '' = rendben, egyébként a hibaüzenet ----------

    function Nev-Hiba([string]$s) {
        if ($s.Trim().Length -lt 1) { return 'A név nem lehet üres.' }
        if ($s.Trim().Length -gt 50) { return 'A név túl hosszú (max 50 karakter).' }
        if ($s -match '[\u00C2\u00C3\u00C4\u00C5\uFFFD]') { return "Rossz kódolású név: '$s'" }
        return ''
    }

    function Szoba-Hiba([string]$s) {
        $n = 0
        if (-not [int]::TryParse($s.Trim(), [ref]$n)) { return "A szoba nem szám: '$s'" }
        if ($n -lt 300 -or $n -gt 319) { return "A szoba 300 és 319 között legyen, nem $n." }
        return ''
    }

    function Datum-Parse([string]$s) {
        $d = [datetime]::MinValue
        $inv = [Globalization.CultureInfo]::InvariantCulture
        if ([datetime]::TryParseExact($s.Trim(), 'yyyy-MM-dd', $inv, [Globalization.DateTimeStyles]::None, [ref]$d)) { return $d }
        if ([datetime]::TryParse($s.Trim(), [ref]$d)) { return $d }
        return $null
    }

    function Datum-Hiba([string]$s) {
        $d = Datum-Parse $s
        if ($null -eq $d) { return "Érvénytelen dátum: '$s' (formátum: 2026-04-15)" }
        if ($d.Date -lt (Get-Date).Date) { return "A dátum múltbeli: $($d.ToString('yyyy-MM-dd'))" }
        return ''
    }

    function Idosav-Hiba([string]$s) {
        if ($engedettSavok -notcontains $s.Trim()) {
            return "Nem engedélyezett idősáv: '$s'. Engedélyezett: $($engedettSavok -join ', ')"
        }
        return ''
    }

    function Program-Hiba([string]$s) {
        if ($programok -notcontains $s.Trim()) {
            return "Ismeretlen program: '$s'. Lehet: $($programok -join ', ')"
        }
        return ''
    }

    # ---------- bekérő: ha van kezdőérték, azt próbálja; hibánál újrakérdez ----------

    function Kerj([string]$cimke, [string]$kezdo, [scriptblock]$ellenor) {
        $ertek = $kezdo
        while ($true) {
            if (-not [string]::IsNullOrWhiteSpace($ertek)) {
                $hiba = & $ellenor $ertek
                if ($hiba -eq '') { return $ertek.Trim() }
                Write-Host "  Hiba: $hiba" -ForegroundColor Red
                if ($NemInteraktiv) { throw $hiba }
            }
            elseif ($NemInteraktiv) {
                throw "Hiányzó adat (nem interaktív módban): $cimke"
            }
            $ertek = Read-Host $cimke
        }
    }

    # ---------- beolvasás: minden sort külön ellenőriz, a hibásat kihagyja ----------

    function Beolvas([string]$utvonal) {
        $script:feldolgozott = 0
        $script:kihagyott = 0
        $eredmeny = New-Object System.Collections.ArrayList

        if (-not (Test-Path -LiteralPath $utvonal -PathType Leaf)) { throw "A fájl nem található: $utvonal" }
        $fejlecSor = Get-Content -LiteralPath $utvonal -Encoding UTF8 -TotalCount 1
        if ([string]::IsNullOrWhiteSpace($fejlecSor)) { throw "A fájl üres: $utvonal" }

        $oszlopok = @()
        foreach ($o in ($fejlecSor -split ',')) { $oszlopok += $o.Trim().Trim('"').ToLower() }
        $kell = 'azonosito', 'nev', 'szoba', 'datum', 'idosav', 'program', 'statusz'
        $hianyzik = @()
        foreach ($k in $kell) { if ($oszlopok -notcontains $k) { $hianyzik += $k } }
        if ($hianyzik.Count -gt 0) { throw "Hiányzó oszlop(ok) a fájlban: $($hianyzik -join ', ')" }

        $sorok = @(Import-Csv -LiteralPath $utvonal -Encoding UTF8)
        if ($sorok.Count -eq 0) { Write-Warning "A fájlban csak fejléc van, adatsor nincs." }

        $sorSzam = 1   # a fejléc az 1. sor
        foreach ($sor in $sorok) {
            $sorSzam++
            $ok = ''
            $d = $null

            if ([string]::IsNullOrWhiteSpace([string]$sor.azonosito)) { $ok = 'hiányzó azonosító' }
            if ($ok -eq '') { $h = Nev-Hiba ([string]$sor.nev); if ($h -ne '') { $ok = $h } }
            if ($ok -eq '') { $h = Szoba-Hiba ([string]$sor.szoba); if ($h -ne '') { $ok = $h } }
            if ($ok -eq '') {
                $d = Datum-Parse ([string]$sor.datum)
                if ($null -eq $d) { $ok = "hibás dátum: '$($sor.datum)'" }
            }
            if ($ok -eq '') { $h = Idosav-Hiba ([string]$sor.idosav); if ($h -ne '') { $ok = $h } }
            if ($ok -eq '') { $h = Program-Hiba ([string]$sor.program); if ($h -ne '') { $ok = $h } }
            if ($ok -eq '') {
                if ($statuszok -notcontains ([string]$sor.statusz).Trim()) { $ok = "ismeretlen státusz: '$($sor.statusz)'" }
            }

            if ($ok -ne '') {
                Write-Warning "$sorSzam. sor kihagyva: $ok"
                $script:kihagyott++
                continue
            }

            $obj = [pscustomobject]@{
                Azonosito = ([string]$sor.azonosito).Trim()
                Nev       = ([string]$sor.nev).Trim()
                Szoba     = [int]$sor.szoba           # az Import-Csv mindent stringként ad!
                Datum     = [datetime]$d
                Idosav    = ([string]$sor.idosav).Trim()
                Program   = ([string]$sor.program).Trim().ToLower()
                Statusz   = ([string]$sor.statusz).Trim().ToLower()
            }
            [void]$eredmeny.Add($obj)
            $script:feldolgozott++
        }
        return @($eredmeny)
    }

    # élő foglalás = nem lemondott és nem elmaradt, adott napon, adott sávban
    function Elo-Lista($lista, [datetime]$nap, [string]$sav) {
        $r = @()
        foreach ($f in $lista) {
            if ($f.Datum.Date -eq $nap.Date -and $f.Idosav -eq $sav -and $f.Statusz -ne 'lemondva' -and $f.Statusz -ne 'elmaradt') {
                $r += $f
            }
        }
        return , $r
    }

    function Hetfo-Napja([datetime]$d) {
        return $d.Date.AddDays( - (([int]$d.DayOfWeek + 6) % 7))
    }

    # ================= 2. FOGLALÁS =================
    function Foglalas-Futtat {
        $mind = @()
        $maxId = 0
        if ((Test-Path -LiteralPath $Path -PathType Leaf) -and ((Get-Item -LiteralPath $Path).Length -gt 0)) {
            $mind = @(Beolvas $Path)
            foreach ($r in (Import-Csv -LiteralPath $Path -Encoding UTF8)) {
                if ([string]$r.azonosito -match '^F-(\d+)$') {
                    $n = [int]$Matches[1]
                    if ($n -gt $maxId) { $maxId = $n }
                }
            }
        }

        $nevKezdo = ''
        if ($nevLista.Count -gt 0) { $nevKezdo = $nevLista[0] }

        $nevV = Kerj 'Név' $nevKezdo { param($x) Nev-Hiba $x }
        $szobaV = [int](Kerj 'Szoba (300-319)' $Szoba { param($x) Szoba-Hiba $x })
        $datumS = Kerj 'Dátum (éééé-hh-nn)' $Datum { param($x) Datum-Hiba $x }
        $datumV = Datum-Parse $datumS

        # időslot + ütközés: ütközésnél új sávot kérünk
        $savKezdo = $Idosav
        $savV = ''
        while ($true) {
            $savV = Kerj ('Időslot (' + ($engedettSavok -join ', ') + ')') $savKezdo { param($x) Idosav-Hiba $x }
            $utk = @(Elo-Lista $mind $datumV $savV)
            if ($utk.Count -eq 0) { break }

            $szabad = @()
            foreach ($s in $engedettSavok) {
                $e = @(Elo-Lista $mind $datumV $s)
                if ($e.Count -eq 0) { $szabad += $s }
            }
            $uzenet = "ÜTKÖZÉS: $($datumV.ToString('yyyy-MM-dd')) $savV már foglalt ($($utk[0].Nev), $($utk[0].Szoba). szoba, $($utk[0].Azonosito))."
            Write-Host $uzenet -ForegroundColor Red
            if ($szabad.Count -eq 0) { throw "Aznapra nincs szabad sáv, válassz másik napot." }
            Write-Host "Szabad sávok aznap: $($szabad -join ', ')" -ForegroundColor Yellow
            if ($NemInteraktiv) { throw $uzenet }
            $savKezdo = ''
        }

        $progV = (Kerj ('Program (' + ($programok -join ', ') + ')') $Program { param($x) Program-Hiba $x }).ToLower()

        $ujId = 'F-{0:d4}' -f ($maxId + 1)
        $csvSor = [pscustomobject]@{
            azonosito = $ujId
            nev       = $nevV
            szoba     = $szobaV
            datum     = $datumV.ToString('yyyy-MM-dd')
            idosav    = $savV
            program   = $progV
            statusz   = 'aktiv'
        }

        if ($PSCmdlet.ShouldProcess($Path, "Új foglalás: $ujId $nevV, $szobaV. szoba, $($csvSor.datum) $savV, $progV")) {
            $csvSor | Export-Csv -LiteralPath $Path -Append -NoTypeInformation -Encoding UTF8
            Write-Host "Foglalás rögzítve: $ujId" -ForegroundColor Green
        }

        # típusos objektum a pipeline-ra
        [pscustomobject]@{
            Azonosito = $ujId
            Nev       = $nevV
            Szoba     = $szobaV
            Datum     = $datumV
            Idosav    = $savV
            Program   = $progV
            Statusz   = 'aktiv'
        }
    }

    # ================= 3. LEKÉRDEZÉS =================
    function Lekerdez-Futtat {
        $mind = @(Beolvas $Path)

        $szobaSzuro = $null
        if ($PSBoundParameters.ContainsKey('Szoba')) {
            $n = 0
            if (-not [int]::TryParse($Szoba.Trim(), [ref]$n)) { throw "A -Szoba szűrő nem szám: '$Szoba'" }
            $szobaSzuro = $n
        }

        $eredmeny = @()
        foreach ($f in $mind) {
            if ($nevLista.Count -gt 0) {
                $egyezik = $false
                foreach ($n in $nevLista) { if ($f.Nev -like $n) { $egyezik = $true } }
                if (-not $egyezik) { continue }
            }
            if ($null -ne $szobaSzuro -and $f.Szoba -ne $szobaSzuro) { continue }
            if ($PSBoundParameters.ContainsKey('Tol') -and $f.Datum.Date -lt $Tol.Date) { continue }
            if ($PSBoundParameters.ContainsKey('Ig') -and $f.Datum.Date -gt $Ig.Date) { continue }
            if ($Statusz -and $f.Statusz -ne $Statusz.Trim().ToLower()) { continue }
            $eredmeny += $f
        }

        $eredmeny | Sort-Object Datum, Idosav
    }

    # ================= 4. RIPORT =================
    function Riport-Futtat {
        $mind = @(Beolvas $Path)
        if ($mind.Count -eq 0) { throw "Nincs feldolgozható sor, nincs mit riportolni." }

        $nevDb = @{}; $nevLem = @{}; $savDb = @{}; $progDb = @{}; $hetDb = @{}
        foreach ($f in $mind) {
            if (-not $nevDb.ContainsKey($f.Nev)) { $nevDb[$f.Nev] = 0; $nevLem[$f.Nev] = 0 }
            $nevDb[$f.Nev]++
            if ($f.Statusz -eq 'lemondva') { $nevLem[$f.Nev]++ }

            if (-not $savDb.ContainsKey($f.Idosav)) { $savDb[$f.Idosav] = 0 }
            $savDb[$f.Idosav]++

            if (-not $progDb.ContainsKey($f.Program)) { $progDb[$f.Program] = 0 }
            $progDb[$f.Program]++

            $het = (Hetfo-Napja $f.Datum).ToString('yyyy-MM-dd')
            if (-not $hetDb.ContainsKey($het)) { $hetDb[$het] = 0 }
            $hetDb[$het]++
        }

        $kiMennyit = @(); $lemArany = @(); $savok = @(); $progok = @(); $hetek = @()
        foreach ($k in $nevDb.Keys) {
            $kiMennyit += [pscustomobject]@{ Nev = $k; Darab = $nevDb[$k] }
            $lemArany += [pscustomobject]@{
                Nev      = $k
                Osszes   = $nevDb[$k]
                Lemondva = $nevLem[$k]
                Szazalek = [math]::Round(100.0 * $nevLem[$k] / $nevDb[$k], 1)
            }
        }
        foreach ($k in $savDb.Keys) { $savok += [pscustomobject]@{ Idosav = $k; Darab = $savDb[$k] } }
        foreach ($k in $progDb.Keys) { $progok += [pscustomobject]@{ Program = $k; Darab = $progDb[$k] } }
        foreach ($k in $hetDb.Keys) { $hetek += [pscustomobject]@{ HetKezdete = $k; Darab = $hetDb[$k] } }

        $kiMennyit = @($kiMennyit | Sort-Object @{ Expression = 'Darab'; Descending = $true }, Nev)
        $lemArany = @($lemArany | Sort-Object @{ Expression = 'Szazalek'; Descending = $true }, Nev)
        $savok = @($savok | Sort-Object @{ Expression = 'Darab'; Descending = $true }, Idosav)
        $progok = @($progok | Sort-Object @{ Expression = 'Darab'; Descending = $true }, Program)
        $hetek = @($hetek | Sort-Object HetKezdete)

        $kimenetSzoveg = ''
        if ($Formatum -eq 'szoveg') {
            $kimenetSzoveg += "=== Ki mennyit foglalt ===`r`n" + (($kiMennyit | Format-Table -AutoSize | Out-String).TrimEnd()) + "`r`n`r`n"
            $kimenetSzoveg += "=== Időslotok (legkelendőbb: $($savok[0].Idosav), $($savok[0].Darab) db) ===`r`n" + (($savok | Format-Table -AutoSize | Out-String).TrimEnd()) + "`r`n`r`n"
            $kimenetSzoveg += "=== Lemondási arány személyenként ===`r`n" + (($lemArany | Format-Table -AutoSize | Out-String).TrimEnd()) + "`r`n`r`n"
            $kimenetSzoveg += "=== Programok (leggyakoribb: $($progok[0].Program), $($progok[0].Darab) db) ===`r`n" + (($progok | Format-Table -AutoSize | Out-String).TrimEnd()) + "`r`n`r`n"
            $kimenetSzoveg += "=== Heti bontás ===`r`n" + (($hetek | Format-Table -AutoSize | Out-String).TrimEnd()) + "`r`n"
        }
        elseif ($Formatum -eq 'json') {
            $egesz = [ordered]@{
                kiMennyitFoglalt = $kiMennyit
                idoslotok        = $savok
                lemondasiArany   = $lemArany
                programok        = $progok
                hetiBontas       = $hetek
            }
            $kimenetSzoveg = $egesz | ConvertTo-Json -Depth 4
        }
        else {
            $sorok = @()
            foreach ($x in $kiMennyit) { $sorok += [pscustomobject]@{ Szekcio = 'ki_mennyit_foglalt'; Kulcs = $x.Nev; Ertek = $x.Darab } }
            foreach ($x in $savok) { $sorok += [pscustomobject]@{ Szekcio = 'idoslot'; Kulcs = $x.Idosav; Ertek = $x.Darab } }
            foreach ($x in $lemArany) { $sorok += [pscustomobject]@{ Szekcio = 'lemondasi_arany_szazalek'; Kulcs = $x.Nev; Ertek = $x.Szazalek } }
            foreach ($x in $progok) { $sorok += [pscustomobject]@{ Szekcio = 'program'; Kulcs = $x.Program; Ertek = $x.Darab } }
            foreach ($x in $hetek) { $sorok += [pscustomobject]@{ Szekcio = 'heti_bontas'; Kulcs = $x.HetKezdete; Ertek = $x.Darab } }
            $kimenetSzoveg = ($sorok | ConvertTo-Csv -NoTypeInformation) -join "`r`n"
        }

        if ($Kimenet) {
            if ($PSCmdlet.ShouldProcess($Kimenet, 'Riport mentése')) {
                Set-Content -LiteralPath $Kimenet -Value $kimenetSzoveg -Encoding UTF8
                Write-Host "Riport elmentve: $Kimenet" -ForegroundColor Green
            }
        }
        else {
            $kimenetSzoveg
        }
    }

    # ================= BÓNUSZ: heti naptár =================
    function Naptar-Futtat {
        $mind = @(Beolvas $Path)
        $alap = Get-Date
        if ($PSBoundParameters.ContainsKey('Tol')) { $alap = $Tol }
        $hetfo = Hetfo-Napja $alap
        $napNevek = 'H', 'K', 'Sze', 'Cs', 'P', 'Szo', 'V'

        $fej = 'Sáv'.PadRight(7)
        for ($n = 0; $n -lt 7; $n++) {
            $fej += ($napNevek[$n] + ' ' + $hetfo.AddDays($n).ToString('MM-dd')).PadRight(14)
        }
        Write-Host $fej -ForegroundColor Cyan

        foreach ($sav in $engedettSavok) {
            Write-Host $sav.PadRight(7) -NoNewline
            for ($n = 0; $n -lt 7; $n++) {
                $nap = $hetfo.AddDays($n)
                $elok = @(Elo-Lista $mind $nap $sav)
                $lemondott = @()
                foreach ($f in $mind) {
                    if ($f.Datum.Date -eq $nap.Date -and $f.Idosav -eq $sav -and $f.Statusz -eq 'lemondva') { $lemondott += $f }
                }

                if ($elok.Count -gt 1) { $szoveg = 'ÜTKÖZÉS'; $szin = 'Red' }
                elseif ($elok.Count -eq 1) { $szoveg = "$($elok[0].Nev)/$($elok[0].Szoba)"; $szin = 'Green' }
                elseif ($lemondott.Count -gt 0) { $szoveg = "x $($lemondott[0].Nev)"; $szin = 'DarkGray' }
                else { $szoveg = '-'; $szin = 'DarkGray' }

                if ($szoveg.Length -gt 13) { $szoveg = $szoveg.Substring(0, 13) }
                Write-Host $szoveg.PadRight(14) -ForegroundColor $szin -NoNewline
            }
            Write-Host ''
        }
    }
}

process {
    # pipeline-ból érkező nevek gyűjtése (ValueFromPipeline)
    foreach ($n in $Nev) {
        if (-not [string]::IsNullOrWhiteSpace($n)) { $nevLista += $n }
    }
}

end {
    try {
        if ($Foglalas) { Foglalas-Futtat }
        elseif ($Riport) { Riport-Futtat }
        elseif ($Naptar) { Naptar-Futtat }
        else { Lekerdez-Futtat }
    }
    catch {
        Write-Error $_.Exception.Message
    }
    finally {
        # Write-Host: nem megy a pipeline-ba, így az Export-Csv sem szennyeződik
        Write-Host "Összegzés: $($script:feldolgozott) sor feldolgozva, $($script:kihagyott) kihagyva." -ForegroundColor Cyan
    }
}
