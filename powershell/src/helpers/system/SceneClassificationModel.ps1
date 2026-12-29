function Get-SceneModelPath {
    [CmdletBinding()]
    param()

    $settings = Get-GlobalSettings
    $configured = $null
    if ($settings -and $settings.PSObject.Properties.Name -contains 'ai' -and $settings.ai -and
        $settings.ai.PSObject.Properties.Name -contains 'models' -and $settings.ai.models -and
        $settings.ai.models.PSObject.Properties.Name -contains 'sceneClassifier') {
        $configured = [string]$settings.ai.models.sceneClassifier.modelPath
    }

    if (-not [string]::IsNullOrWhiteSpace($configured)) {
        return $configured
    }

    $defaultPath = Join-Path $PSScriptRoot '..\..\requirements\models\places365-resnet50.onnx'
    $resolved = Resolve-Path -LiteralPath $defaultPath -ErrorAction SilentlyContinue
    if ($resolved) {
        return $resolved.Path
    }

    return [System.IO.Path]::GetFullPath($defaultPath)
}

function Test-SceneModelAvailable {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$ModelPath
    )

    if ([string]::IsNullOrWhiteSpace($ModelPath)) {
        $ModelPath = Get-SceneModelPath
    }

    if ([string]::IsNullOrWhiteSpace($ModelPath) -or -not (Test-Path -LiteralPath $ModelPath)) {
        return $false
    }

    try {
        return [bool](Test-OnnxRuntimeAvailable -ModelPath $ModelPath)
    }
    catch {
        return $false
    }
}

function Get-SceneGroupMap {
    [CmdletBinding()]
    param()

    if ($null -eq $script:SceneGroupMap) {
        $script:SceneGroupMap = @{
            'art_gallery'             = 'indoor-cultural'
            'art_studio'              = 'indoor-cultural'
            'museum/indoor'           = 'indoor-cultural'
            'library/indoor'          = 'indoor-cultural'
            'archive'                 = 'indoor-cultural'

            'bedroom'                 = 'indoor-domestic'
            'bathroom'                = 'indoor-domestic'
            'living_room'             = 'indoor-domestic'
            'kitchen'                 = 'indoor-domestic'
            'dining_room'             = 'indoor-domestic'
            'childs_room'             = 'indoor-domestic'
            'dorm_room'               = 'indoor-domestic'
            'home_office'             = 'indoor-domestic'
            'closet'                  = 'indoor-domestic'

            'office'                  = 'indoor-work'
            'conference_room'         = 'indoor-work'
            'classroom'               = 'indoor-work'
            'hospital_room'           = 'indoor-work'
            'locker_room'             = 'indoor-work'

            'beach'                   = 'outdoor-nature'
            'mountain'                = 'outdoor-nature'
            'forest_path'             = 'outdoor-nature'
            'field/cultivated'        = 'outdoor-nature'
            'desert/sand'             = 'outdoor-nature'
            'lake/natural'            = 'outdoor-nature'
            'waterfall'               = 'outdoor-nature'
            'canyon'                  = 'outdoor-nature'
            'sky'                     = 'outdoor-nature'
            'snowfield'               = 'outdoor-nature'
            'swamp'                   = 'outdoor-nature'
            'rainforest'              = 'outdoor-nature'

            'street'                  = 'outdoor-urban'
            'downtown'                = 'outdoor-urban'
            'shopping_mall/indoor'    = 'outdoor-urban'
            'parking_lot'             = 'outdoor-urban'
            'plaza'                   = 'outdoor-urban'
            'alley'                   = 'outdoor-urban'
            'bridge'                  = 'outdoor-urban'
            'tower'                   = 'outdoor-urban'
            'construction_site'       = 'outdoor-urban'
            'stadium/outdoor'         = 'outdoor-urban'

            'restaurant'              = 'food-object'
            'food_court'              = 'food-object'
            'bakery/shop'             = 'food-object'
            'coffee_shop'             = 'food-object'
            'bar'                     = 'food-object'
            'cafeteria'               = 'food-object'

            'airport_terminal'        = 'vehicle'
            'train_station/platform'  = 'vehicle'
            'gas_station'             = 'vehicle'
            'garage/indoor'           = 'vehicle'
            'highway'                 = 'vehicle'
            'cockpit'                 = 'vehicle'
        }
    }

    return $script:SceneGroupMap
}

function Get-Places365Labels {
    [CmdletBinding()]
    param()

    if ($null -ne $script:Places365Labels -and $script:Places365Labels.Count -eq 365) {
        return $script:Places365Labels
    }

    $raw = @'
/a/abbey
/a/airplane_cabin
/a/airport_terminal
/a/alley
/a/amphitheater
/a/amusement_arcade
/a/amusement_park
/a/apartment_building/outdoor
/a/aquarium
/a/aqueduct
/a/arch
/a/archive
/a/arrival_gate/outdoor
/a/art_gallery
/a/art_studio
/a/artists_loft
/a/assembly_line
/a/atrium/public
/a/attic
/a/auditorium
/a/auto_factory
/b/badlands
/b/ball_pit
/b/ballroom
/b/bamboo_forest
/b/banquet_hall
/b/bar
/b/barn
/b/barndoor
/b/baseball_field
/b/basement
/b/basketball_court/indoor
/b/bathroom
/b/bazaar/indoor
/b/bazaar/outdoor
/b/beach
/b/beach_house
/b/bedroom
/b/berth
/b/biology_laboratory
/b/boardwalk
/b/boat_deck
/b/bookstore
/b/booth/indoor
/b/botanical_garden
/b/bowling_alley
/b/boxing_ring
/b/bridge
/b/building_facade
/b/bullring
/c/cafeteria
/c/campsite
/c/campus
/c/candy_store
/c/canyon
/c/car_interior
/c/carrousel
/c/castle
/c/catacomb
/c/cemetery
/c/chalet
/c/chemistry_lab
/c/childs_room
/c/church/indoor
/c/church/outdoor
/c/classroom
/c/clean_room
/c/cliff
/c/cloister/indoor
/c/closet
/c/clothing_store
/c/coast
/c/cockpit
/c/coffee_shop
/c/computer_room
/c/conference_center
/c/conference_room
/c/construction_site
/c/corn_field
/c/corridor
/c/cottage
/c/courthouse
/c/courtyard
/c/creek
/c/crevasse
/c/crosswalk
/d/dam
/d/delicatessen
/d/department_store
/d/desert/sand
/d/desert/vegetation
/d/desert_road
/d/diner/indoor
/d/diner/outdoor
/d/dining_hall
/d/dining_room
/d/discotheque
/d/dock
/d/dorm_room
/d/downtown
/d/driveway
/d/drugstore
/e/elevator/door
/e/elevator_lobby
/e/elevator_shaft
/e/embassy
/e/engine_room
/e/entrance_hall
/e/escalator/indoor
/e/excavation
/f/fairway
/f/fastfood_restaurant
/f/field/cultivated
/f/field/wild
/f/fire_escape
/f/fire_station
/f/fishpond
/f/flea_market/indoor
/f/florist_shop/indoor
/f/food_court
/f/football_field
/f/forest/broadleaf
/f/forest/needleleaf
/f/forest_path
/f/forest_road
/f/formal_garden
/f/fountain
/g/galley
/g/garage/indoor
/g/garage/outdoor
/g/gas_station
/g/gazebo/exterior
/g/gift_shop
/g/glacier
/g/golf_course
/g/greenhouse/indoor
/g/greenhouse/outdoor
/g/grotto
/g/gymnasium/indoor
/h/hangar/indoor
/h/hangar/outdoor
/h/harbor
/h/hardware_store
/h/hayfield
/h/heliport
/h/highway
/h/home_office
/h/home_theater
/h/hospital
/h/hospital_room
/h/hot_spring
/h/hotel/outdoor
/h/hotel_room
/h/house
/h/hunting_lodge/outdoor
/i/ice_cream_parlor
/i/ice_floe
/i/ice_shelf
/i/ice_skating_rink/indoor
/i/ice_skating_rink/outdoor
/i/iceberg
/i/igloo
/i/industrial_area
/i/inn/outdoor
/i/islet
/j/jacuzzi/indoor
/j/jail_cell
/j/japanese_garden
/k/kasbah
/k/kennel/outdoor
/k/kindergarden_classroom
/k/kitchen
/l/lagoon
/l/lake/natural
/l/landfill
/l/laundromat
/l/lave_field
/l/library/indoor
/l/lighthouse
/l/living_room
/l/loading_dock
/l/lobby
/l/lock_chamber
/l/locker_room
/m/mansion
/m/manufactured_home
/m/market/indoor
/m/market/outdoor
/m/marsh
/m/martial_arts_gym
/m/mausoleum
/m/medina
/m/moat/water
/m/mosque/outdoor
/m/motel
/m/mountain
/m/mountain_snowy
/m/movie_theater/indoor
/m/museum/indoor
/m/museum/outdoor
/n/natural_history_museum
/n/nursery
/o/ocean
/o/office
/o/office_building
/o/oil_refinery/outdoor
/o/operating_room
/o/orchard
/p/pagoda
/p/palace
/p/pantry
/p/park
/p/parking_garage/indoor
/p/parking_garage/outdoor
/p/parking_lot
/p/pasture
/p/patio
/p/pharmacy
/p/physics_laboratory
/p/picnic_area
/p/pier
/p/pizzeria
/p/playground
/p/plaza
/p/pond
/p/poolroom/home
/p/promenade
/r/raceway
/r/raft
/r/railroad_track
/r/rainforest
/r/reception
/r/recreation_room
/r/repair_shop
/r/residential_neighborhood
/r/restaurant
/r/restaurant_kitchen
/r/restaurant_patio
/r/rice_paddy
/r/river
/r/rock_arch
/r/rope_bridge
/r/ruin
/r/runway
/s/sandbox
/s/sauna
/s/schoolhouse
/s/server_room
/s/shed
/s/shoe_shop
/s/shopfront
/s/shopping_mall/indoor
/s/shower
/s/ski_resort
/s/ski_slope
/s/sky
/s/skyscraper
/s/slum
/s/snowfield
/s/soccer_field
/s/spa/indoor
/s/stable/outdoor
/s/stadium/baseball
/s/stadium/football
/s/stadium/outdoor
/s/stadium/soccer
/s/stage/indoor
/s/stage/outdoor
/s/staircase
/s/storage_room
/s/street
/s/subway_station/platform
/s/supermarket
/s/sushi_bar
/s/swamp
/s/swimming_pool/indoor
/s/swimming_pool/outdoor
/s/synagogue/outdoor
/t/television_room
/t/television_studio
/t/temple/asia
/t/throne_room
/t/ticket_booth
/t/topiary_garden
/t/tower
/t/toyshop
/t/train_interior
/t/train_station/platform
/t/tree_farm
/t/tree_house
/t/trench
/u/underwater/ocean_deep
/u/utility_room
/v/valley
/v/vegetable_garden
/v/veterinarians_office
/v/viaduct
/v/videostore
/v/village
/v/vineyard/outdoor
/v/volcano
/w/waiting_room
/w/water_tower
/w/waterfall
/w/watering_hole
/w/wave
/w/wet_bar
/w/wheat_field
/w/wind_farm
/w/windmill
/w/wine_cellar/barrel_storage
/w/wine_cellar/bottle_storage
/w/wrestling_ring/indoor
/y/yard
/z/zen_garden
'@

    $labels = [System.Collections.Generic.List[string]]::new()
    foreach ($line in ($raw -split "`n")) {
        $trimmed = $line.Trim()
        if (-not [string]::IsNullOrWhiteSpace($trimmed)) {
            $labels.Add($trimmed)
        }
    }

    $script:Places365Labels = $labels
    return $script:Places365Labels
}

function Convert-OnnxSceneOutput {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][single[]]$FlatValues,
        [Parameter(Mandatory = $true)][int]$Count,
        [Parameter(Mandatory = $false)][int]$TopK = 3
    )

    if ($Count -le 0 -or $FlatValues.Count -eq 0) {
        return [PSCustomObject]@{
            SceneGroup  = 'general'
            SceneLabels = @()
            TopScores   = @()
        }
    }

    $labels = Get-Places365Labels
    $sceneMap = Get-SceneGroupMap

    $max = [double]$FlatValues[0]
    for ($i = 1; $i -lt $Count; $i++) {
        $v = [double]$FlatValues[$i]
        if ($v -gt $max) { $max = $v }
    }

    $exps = [double[]]::new($Count)
    $sum = 0.0
    for ($i = 0; $i -lt $Count; $i++) {
        $e = [math]::Exp([double]$FlatValues[$i] - $max)
        $exps[$i] = $e
        $sum += $e
    }

    if ($sum -le 0.0) {
        return [PSCustomObject]@{
            SceneGroup  = 'general'
            SceneLabels = @()
            TopScores   = @()
        }
    }

    for ($i = 0; $i -lt $Count; $i++) {
        $exps[$i] /= $sum
    }

    $indexed = [System.Collections.ArrayList]::new()
    for ($i = 0; $i -lt $Count; $i++) {
        [void]$indexed.Add([PSCustomObject]@{ Index = $i; Score = $exps[$i] })
    }

    $top = @($indexed | Sort-Object Score -Descending | Select-Object -First $TopK)
    $topLabelsList = [System.Collections.Generic.List[string]]::new()
    $topScoresList = [System.Collections.Generic.List[double]]::new()

    foreach ($t in $top) {
        $labelRaw = if ($t.Index -lt $labels.Count) { [string]$labels[$t.Index] } else { "scene-$($t.Index)" }
        $labelClean = $labelRaw -replace '^/[a-z]/', ''
        $topLabelsList.Add(($labelClean -replace '_', '-' -replace '/', '-'))
        $topScoresList.Add([double]$t.Score)
    }

    $top1Raw = if ($top.Count -gt 0 -and $top[0].Index -lt $labels.Count) { [string]$labels[$top[0].Index] } else { '' }
    $top1Clean = $top1Raw -replace '^/[a-z]/', ''
    $sceneGroup = if ($sceneMap.ContainsKey($top1Clean)) { [string]$sceneMap[$top1Clean] } else { 'general' }

    return [PSCustomObject]@{
        SceneGroup  = $sceneGroup
        SceneLabels = [string[]]$topLabelsList.ToArray()
        TopScores   = [double[]]$topScoresList.ToArray()
    }
}

function Invoke-OnnxSceneInference {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ImagePath,
        [Parameter(Mandatory = $true)][string]$ModelPath
    )

    if (-not (Test-Path -LiteralPath $ImagePath) -or -not (Test-Path -LiteralPath $ModelPath)) {
        return $null
    }

    $onnxAsm = $script:__OnnxAssembly
    if ($null -eq $onnxAsm) {
        $onnxAsm = script:Import-OnnxAssembly
    }
    if ($null -eq $onnxAsm) { return $null }

    try {
        $sessionType    = $onnxAsm.GetType('Microsoft.ML.OnnxRuntime.InferenceSession')
        $namedOnnxType  = $onnxAsm.GetType('Microsoft.ML.OnnxRuntime.NamedOnnxValue')
        $tensorType     = $onnxAsm.GetType('Microsoft.ML.OnnxRuntime.Tensors.DenseTensor`1').MakeGenericType([single])
        $bf             = [System.Reflection.BindingFlags]::NonPublic -bor [System.Reflection.BindingFlags]::Instance

        $session = $null
        try {
            $session = [Activator]::CreateInstance($sessionType, $ModelPath)
            $inputName  = [string]($session.InputMetadata.Keys  | Select-Object -First 1)
            $inputDims  = [int[]]$session.InputMetadata[$inputName].Dimensions
            $szH        = if ($inputDims.Count -ge 3 -and $inputDims[2] -gt 0) { $inputDims[2] } else { 224 }
            $szW        = if ($inputDims.Count -ge 4 -and $inputDims[3] -gt 0) { $inputDims[3] } else { $szH }
            $pixelCount = $szH * $szW
            $buffer     = [single[]]::new($pixelCount * 3)

            Add-Type -AssemblyName System.Drawing | Out-Null
            $image = [System.Drawing.Image]::FromFile($ImagePath)
            try {
                $bitmap   = [System.Drawing.Bitmap]::new($szW, $szH, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
                $graphics = $null
                try {
                    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
                    $graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                    $graphics.DrawImage($image, 0, 0, $szW, $szH)
                }
                finally {
                    if ($null -ne $graphics) { $graphics.Dispose() }
                }
                $rect       = [System.Drawing.Rectangle]::new(0, 0, $szW, $szH)
                $bitmapData = $bitmap.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
                try {
                    $stride   = [math]::Abs($bitmapData.Stride)
                    $rawBytes = [byte[]]::new($stride * $szH)
                    [System.Runtime.InteropServices.Marshal]::Copy($bitmapData.Scan0, $rawBytes, 0, $rawBytes.Length)
                    for ($y = 0; $y -lt $szH; $y++) {
                        $rowOff = $y * $stride
                        for ($x = 0; $x -lt $szW; $x++) {
                            $b    = $rowOff + ($x * 3)
                            $idx  = $y * $szW + $x
                            $buffer[$idx]                   = $rawBytes[$b + 2] / 255.0
                            $buffer[$pixelCount + $idx]     = $rawBytes[$b + 1] / 255.0
                            $buffer[2 * $pixelCount + $idx] = $rawBytes[$b]     / 255.0
                        }
                    }
                }
                finally {
                    $bitmap.UnlockBits($bitmapData)
                    $bitmap.Dispose()
                }
            }
            finally {
                $image.Dispose()
            }

            $tensor   = [Activator]::CreateInstance($tensorType, [object]($pixelCount * 3))
            $bufProp  = $tensorType.GetProperty('Buffer')
            $memObj   = $bufProp.GetValue($tensor)
            $objFld   = [System.Memory[single]].GetField('_object', $bf)
            $innerArr = $objFld.GetValue($memObj)
            [System.Array]::Copy($buffer, $innerArr, $buffer.Length)
            $dims    = [int[]]::new(4); $dims[0]=1; $dims[1]=3; $dims[2]=$szH; $dims[3]=$szW
            $strides = [int[]]::new(4); $strides[0]=[int]($pixelCount*3); $strides[1]=[int]$pixelCount; $strides[2]=[int]$szW; $strides[3]=1
            $tensorType.GetField('dimensions', $bf).SetValue($tensor, $dims)
            $tensorType.GetField('strides',    $bf).SetValue($tensor, $strides)

            $createMethod  = $namedOnnxType.GetMethods() | Where-Object { $_.Name -eq 'CreateFromTensor' -and $_.GetParameters().Count -eq 2 } | Select-Object -First 1
            $createGeneric = $createMethod.MakeGenericMethod([single])
            $invokeArgs    = [object[]]::new(2)
            $invokeArgs[0] = $inputName
            $invokeArgs[1] = $tensor
            $namedInput    = $createGeneric.Invoke($null, $invokeArgs)
            $inputsArray   = [System.Array]::CreateInstance($namedOnnxType, 1)
            $inputsArray.SetValue($namedInput, 0)

            $outputs = $null
            try {
                $outputs = $session.Run($inputsArray)
                if ($null -eq $outputs -or $outputs.Count -eq 0) { return $null }

                $outItem         = $outputs[0]
                $valuePropP      = $outItem.GetType().GetProperty('Value')
                $outputTensorRaw = $valuePropP.GetValue($outItem)
                $tBufProp        = $outputTensorRaw.GetType().GetProperty('Buffer')
                $tMemObj         = $tBufProp.GetValue($outputTensorRaw)
                $tObjFld         = [System.Memory[single]].GetField('_object', $bf)
                $ortTensor       = $tObjFld.GetValue($tMemObj)
                $countFld        = $ortTensor.GetType().GetField('<Count>k__BackingField', $bf)
                $ptrFld          = $ortTensor.GetType().GetField('_dataBufferPointer', $bf)
                $count           = [int]$countFld.GetValue($ortTensor)
                $ptr             = [System.IntPtr]$ptrFld.GetValue($ortTensor)
                $flatValues      = [single[]]::new($count)
                [System.Runtime.InteropServices.Marshal]::Copy($ptr, $flatValues, 0, $count)

                return Convert-OnnxSceneOutput -FlatValues $flatValues -Count $count
            }
            finally {
                if ($null -ne $outputs -and $outputs -is [System.IDisposable]) { $outputs.Dispose() }
            }
        }
        finally {
            if ($null -ne $session -and $session -is [System.IDisposable]) { $session.Dispose() }
        }
    }
    catch {
        Write-Verbose "Invoke-OnnxSceneInference: failed for '$ImagePath': $($_.Exception.Message)"
        return $null
    }
}

function Invoke-OnnxSceneInferenceBatch {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][string[]]$ImagePaths,
        [Parameter(Mandatory = $true)][string]$ModelPath,
        [Parameter(Mandatory = $false)][int]$ThrottleLimit = 0
    )

    if ($null -eq $ImagePaths -or $ImagePaths.Count -eq 0) {
        return @()
    }

    if (-not (Test-Path -LiteralPath $ModelPath)) {
        throw "ONNX model path '$ModelPath' not found."
    }

    $onnxAsm = script:Import-OnnxAssembly
    if ($null -eq $onnxAsm) {
        throw 'ONNX Runtime is not available on this system.'
    }

    $workerCount = if ($ThrottleLimit -gt 0) {
        [Math]::Max(1, [Math]::Min($ThrottleLimit, $ImagePaths.Count))
    }
    else {
        [Math]::Max(1, [Math]::Min([Environment]::ProcessorCount - 1, $ImagePaths.Count))
    }

    if ($workerCount -le 1) {
        $serialResults = [System.Collections.ArrayList]::new()
        foreach ($path in $ImagePaths) {
            $scene = Invoke-OnnxSceneInference -ImagePath $path -ModelPath $ModelPath
            if ($null -eq $scene) {
                [void]$serialResults.Add([PSCustomObject]@{ Path = $path; Error = $true; SceneGroup = 'general'; SceneLabels = @() })
            }
            else {
                [void]$serialResults.Add([PSCustomObject]@{ Path = $path; Error = $false; SceneGroup = $scene.SceneGroup; SceneLabels = $scene.SceneLabels })
            }
        }
        return $serialResults
    }

    Add-Type -AssemblyName System.Drawing | Out-Null

    $sessionType = $onnxAsm.GetType('Microsoft.ML.OnnxRuntime.InferenceSession')
    $probeSession = $null
    $modelH = 224
    $modelW = 224
    try {
        $probeSession = [Activator]::CreateInstance($sessionType, $ModelPath)
        $probeInputName = [string]($probeSession.InputMetadata.Keys | Select-Object -First 1)
        $probeDims = [int[]]$probeSession.InputMetadata[$probeInputName].Dimensions
        $modelH = if ($probeDims.Count -ge 3 -and $probeDims[2] -gt 0) { $probeDims[2] } else { 224 }
        $modelW = if ($probeDims.Count -ge 4 -and $probeDims[3] -gt 0) { $probeDims[3] } else { $modelH }
    }
    finally {
        if ($null -ne $probeSession -and $probeSession -is [System.IDisposable]) { $probeSession.Dispose() }
    }

    $allPaths = @($ImagePaths)
    $totalPaths = $allPaths.Count
    $baseSize = [int]([Math]::Floor($totalPaths / $workerCount))
    $remainder = $totalPaths % $workerCount
    $offset = 0
    $subBatches = [System.Collections.ArrayList]::new()
    for ($wi = 0; $wi -lt $workerCount; $wi++) {
        $chunkSize = $baseSize + ($wi -lt $remainder ? 1 : 0)
        $chunk = [string[]]::new($chunkSize)
        [System.Array]::Copy($allPaths, $offset, $chunk, 0, $chunkSize)
        [void]$subBatches.Add($chunk)
        $offset += $chunkSize
    }

    $onnxDllPath = $script:__OnnxAssembly?.Location
    $labelsObj = Get-Places365Labels
    $sceneLabels = if ($labelsObj -is [System.Collections.IEnumerable] -and -not ($labelsObj -is [string])) {
        @($labelsObj)
    }
    else {
        @([string]$labelsObj)
    }
    $sceneMap = Get-SceneGroupMap
    $capturedModelPath = $ModelPath
    $capturedModelH = $modelH
    $capturedModelW = $modelW

    $parallelResults = $subBatches | ForEach-Object -ThrottleLimit $workerCount -Parallel {
        $subBatch = $_
        $dllPath = $using:onnxDllPath
        $asm = if ($dllPath -and (Test-Path -LiteralPath $dllPath)) {
            [System.Reflection.Assembly]::LoadFrom($dllPath)
        }
        else {
            [System.Reflection.Assembly]::Load('Microsoft.ML.OnnxRuntime')
        }

        $sessionTypeP = $asm.GetType('Microsoft.ML.OnnxRuntime.InferenceSession')
        $namedOnnxTypeP = $asm.GetType('Microsoft.ML.OnnxRuntime.NamedOnnxValue')
        $tensorTypeP = $asm.GetType('Microsoft.ML.OnnxRuntime.Tensors.DenseTensor`1').MakeGenericType([single])
        $bf = [System.Reflection.BindingFlags]::NonPublic -bor [System.Reflection.BindingFlags]::Instance

        Add-Type -AssemblyName System.Drawing | Out-Null

        $sessP = $null
        try {
            $sessP = [Activator]::CreateInstance($sessionTypeP, $using:capturedModelPath)
            $inputNameP = [string]($sessP.InputMetadata.Keys | Select-Object -First 1)

            $createMethodP = $namedOnnxTypeP.GetMethods() | Where-Object { $_.Name -eq 'CreateFromTensor' -and $_.GetParameters().Count -eq 2 } | Select-Object -First 1
            $createGenericP = $createMethodP.MakeGenericMethod([single])

            $szH = $using:capturedModelH
            $szW = $using:capturedModelW
            $pixelCount = $szH * $szW
            $labels = $using:sceneLabels
            $groupMap = $using:sceneMap

            $workerResults = [System.Collections.Generic.List[object]]::new()

            foreach ($path in $subBatch) {
                $result = [PSCustomObject]@{ Path = $path; Error = $true; SceneGroup = 'general'; SceneLabels = @() }
                try {
                    if (-not (Test-Path -LiteralPath $path)) { throw "File not found: $path" }

                    $buffer = [single[]]::new($pixelCount * 3)
                    $image = [System.Drawing.Image]::FromFile($path)
                    try {
                        $bitmap = [System.Drawing.Bitmap]::new($szW, $szH, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
                        $graphics = $null
                        try {
                            $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
                            $graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                            $graphics.DrawImage($image, 0, 0, $szW, $szH)
                        }
                        finally {
                            if ($null -ne $graphics) { $graphics.Dispose() }
                        }

                        $rect = [System.Drawing.Rectangle]::new(0, 0, $szW, $szH)
                        $bitmapData = $bitmap.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
                        try {
                            $stride = [math]::Abs($bitmapData.Stride)
                            $rawBytes = [byte[]]::new($stride * $szH)
                            [System.Runtime.InteropServices.Marshal]::Copy($bitmapData.Scan0, $rawBytes, 0, $rawBytes.Length)
                            for ($y = 0; $y -lt $szH; $y++) {
                                $rowOff = $y * $stride
                                for ($x = 0; $x -lt $szW; $x++) {
                                    $b = $rowOff + ($x * 3)
                                    $idx = $y * $szW + $x
                                    $buffer[$idx] = $rawBytes[$b + 2] / 255.0
                                    $buffer[$pixelCount + $idx] = $rawBytes[$b + 1] / 255.0
                                    $buffer[2 * $pixelCount + $idx] = $rawBytes[$b] / 255.0
                                }
                            }
                        }
                        finally {
                            $bitmap.UnlockBits($bitmapData)
                            $bitmap.Dispose()
                        }
                    }
                    finally {
                        $image.Dispose()
                    }

                    $tensor = [Activator]::CreateInstance($tensorTypeP, [object]($pixelCount * 3))
                    $bufProp = $tensorTypeP.GetProperty('Buffer')
                    $memObj = $bufProp.GetValue($tensor)
                    $objFld = [System.Memory[single]].GetField('_object', $bf)
                    $innerArr = $objFld.GetValue($memObj)
                    [System.Array]::Copy($buffer, $innerArr, $buffer.Length)

                    $dims = [int[]]::new(4); $dims[0] = 1; $dims[1] = 3; $dims[2] = $szH; $dims[3] = $szW
                    $strides = [int[]]::new(4); $strides[0] = [int]($pixelCount * 3); $strides[1] = [int]$pixelCount; $strides[2] = [int]$szW; $strides[3] = 1
                    $tensorTypeP.GetField('dimensions', $bf).SetValue($tensor, $dims)
                    $tensorTypeP.GetField('strides', $bf).SetValue($tensor, $strides)

                    $invokeArgs = [object[]]::new(2)
                    $invokeArgs[0] = $inputNameP
                    $invokeArgs[1] = $tensor
                    $namedInput = $createGenericP.Invoke($null, $invokeArgs)
                    $inputsArray = [System.Array]::CreateInstance($namedOnnxTypeP, 1)
                    $inputsArray.SetValue($namedInput, 0)

                    $outputs = $null
                    try {
                        $outputs = $sessP.Run($inputsArray)
                        if ($null -eq $outputs -or $outputs.Count -eq 0) { throw 'No ONNX outputs.' }

                        $outItem = $outputs[0]
                        $valuePropP = $outItem.GetType().GetProperty('Value')
                        $outputTensorRaw = $valuePropP.GetValue($outItem)
                        $tBufProp = $outputTensorRaw.GetType().GetProperty('Buffer')
                        $tMemObj = $tBufProp.GetValue($outputTensorRaw)
                        $tObjFld = [System.Memory[single]].GetField('_object', $bf)
                        $ortTensor = $tObjFld.GetValue($tMemObj)
                        $countFld = $ortTensor.GetType().GetField('<Count>k__BackingField', $bf)
                        $ptrFld = $ortTensor.GetType().GetField('_dataBufferPointer', $bf)
                        $count = [int]$countFld.GetValue($ortTensor)
                        $ptr = [System.IntPtr]$ptrFld.GetValue($ortTensor)
                        $flatValues = [single[]]::new($count)
                        [System.Runtime.InteropServices.Marshal]::Copy($ptr, $flatValues, 0, $count)

                        if ($count -le 0) { throw 'Empty output tensor.' }

                        $max = [double]$flatValues[0]
                        for ($i = 1; $i -lt $count; $i++) {
                            $v = [double]$flatValues[$i]
                            if ($v -gt $max) { $max = $v }
                        }

                        $exps = [double[]]::new($count)
                        $sum = 0.0
                        for ($i = 0; $i -lt $count; $i++) {
                            $e = [math]::Exp([double]$flatValues[$i] - $max)
                            $exps[$i] = $e
                            $sum += $e
                        }
                        if ($sum -le 0.0) { throw 'Softmax sum was zero.' }

                        for ($i = 0; $i -lt $count; $i++) { $exps[$i] /= $sum }

                        $indexed = [System.Collections.ArrayList]::new()
                        for ($i = 0; $i -lt $count; $i++) {
                            [void]$indexed.Add([PSCustomObject]@{ Index = $i; Score = $exps[$i] })
                        }

                        $top = @($indexed | Sort-Object Score -Descending | Select-Object -First 3)
                        $topLabels = [System.Collections.Generic.List[string]]::new()
                        foreach ($t in $top) {
                            $raw = if ($t.Index -lt $labels.Count) { [string]$labels[$t.Index] } else { "scene-$($t.Index)" }
                            $clean = $raw -replace '^/[a-z]/', ''
                            $topLabels.Add(($clean -replace '_', '-' -replace '/', '-'))
                        }

                        $top1Raw = if ($top.Count -gt 0 -and $top[0].Index -lt $labels.Count) { [string]$labels[$top[0].Index] } else { '' }
                        $top1Clean = $top1Raw -replace '^/[a-z]/', ''
                        $sceneGroup = if ($groupMap.ContainsKey($top1Clean)) { [string]$groupMap[$top1Clean] } else { 'general' }

                        $result = [PSCustomObject]@{
                            Path       = $path
                            Error      = $false
                            SceneGroup = $sceneGroup
                            SceneLabels = [string[]]$topLabels.ToArray()
                        }
                    }
                    finally {
                        if ($null -ne $outputs -and $outputs -is [System.IDisposable]) { $outputs.Dispose() }
                    }
                }
                catch {
                    $result = [PSCustomObject]@{ Path = $path; Error = $true; SceneGroup = 'general'; SceneLabels = @() }
                }

                $workerResults.Add($result)
            }

            return $workerResults
        }
        finally {
            if ($null -ne $sessP -and $sessP -is [System.IDisposable]) { $sessP.Dispose() }
        }
    }

    $list = [System.Collections.ArrayList]::new()
    foreach ($r in @($parallelResults)) { [void]$list.Add($r) }
    return $list
}
