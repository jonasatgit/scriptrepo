#************************************************************************************************************
# Disclaimer
#
# This sample script is not supported under any Microsoft standard support program or service. This sample
# script is provided AS IS without warranty of any kind. Microsoft further disclaims all implied warranties
# including, without limitation, any implied warranties of merchantability or of fitness for a particular
# purpose. The entire risk arising out of the use or performance of this sample script and documentation
# remains with you. In no event shall Microsoft, its authors, or anyone else involved in the creation,
# production, or delivery of this script be liable for any damages whatsoever (including, without limitation,
# damages for loss of business profits, business interruption, loss of business information, or other
# pecuniary loss) arising out of the use of or inability to use this sample script or documentation, even
# if Microsoft has been advised of the possibility of such damages.
#
#************************************************************************************************************
    


Describe 'Performance counter catalog and instance matching' {
    BeforeEach {
        $scriptPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'Get-PerfCounterListUI.ps1'
        $tokens = $null
        $parseErrors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$tokens, [ref]$parseErrors)
        if ($parseErrors.Count) { throw ($parseErrors -join [Environment]::NewLine) }

        # Load the data helpers without opening a window or querying the local machine.
        foreach ($name in 'Set-PerfCounterFilter', 'New-PerfInstanceTable', 'Set-PerfSelectedCounter', 'Update-PerfStatus')
        {
            $definition = $ast.Find({
                param($node)
                $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name
            }, $true)
            . ([scriptblock]::Create($definition.Extent.Text))
        }

        $assignment = $ast.Find({
            param($node)
            $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and
                $node.Left.Extent.Text -eq '$loadCounters'
        }, $true)
        $discovery = [scriptblock]::Create($assignment.Right.Extent.Text.Trim().TrimStart('{').TrimEnd('}'))

        Mock Get-Counter {
            [pscustomobject]@{
                CounterSetName = 'Test [set]'
                Description = "A description with O'Brien and 100% literal text"
                Paths = @('\Test\Rate (a+b)', '\Test\Rate aab', '\Test\No instances')
                PathsWithInstances = @(
                    '\Test(parent/child#1)\Rate (a+b)'
                    '\Test(other)\Rate (a+b)'
                    '\Test(other)\Rate aab'
                )
            }
        }
        $model = & $discovery
    }

    It 'matches literal counter names instead of interpreting them as regular expressions' {
        $model.Counters.Rows.Count | Should -Be 3
        $model.Counters.Rows[0].InstanceCount | Should -Be 2
        $model.Counters.Rows[1].InstanceCount | Should -Be 1
        $model.Instances[0][0] | Should -Be '\Test(parent/child#1)\Rate (a+b)'
        $model.Instances[1][0] | Should -Be '\Test(other)\Rate aab'
    }

    It 'keeps counters that currently have no instances' {
        $model.Counters.Rows[2].InstanceCount | Should -Be 0
        $view = [System.Data.DataView]::new($model.Counters)
        $instances = New-PerfInstanceTable -Counter $view[2] -Paths $model.Instances[2]
        $instances.Rows.Count | Should -Be 0
    }

    It 'exposes complete paths and parent/child instance names for copying' {
        $view = [System.Data.DataView]::new($model.Counters)
        $instances = New-PerfInstanceTable -Counter $view[0] -Paths $model.Instances[0]
        $instances.Rows[0].InstanceName | Should -Be 'parent/child#1'
        $instances.Rows[0].CounterInstance | Should -Be '\Test(parent/child#1)\Rate (a+b)'
        $instances.Rows[0].CounterName | Should -Be 'Rate (a+b)'
        $instances.Rows[0].CounterSetName | Should -Be 'Test [set]'
    }

    It 'ANDs case-insensitive terms across different fields' {
        $view = [System.Data.DataView]::new($model.Counters)
        Set-PerfCounterFilter -View $view -Text 'TEST aab LITERAL'
        $view.Count | Should -Be 1
        $view[0].CounterName | Should -Be 'Rate aab'
        Set-PerfCounterFilter -View $view -Text 'missing'
        $view.Count | Should -Be 0
        Set-PerfCounterFilter -View $view -Text " `t "
        $view.Count | Should -Be 3
    }

    It 'treats apostrophes, brackets, percent signs, and asterisks literally' {
        $view = [System.Data.DataView]::new($model.Counters)
        Set-PerfCounterFilter -View $view -Text "[set] O'Brien 100%"
        $view.Count | Should -Be 3
        Set-PerfCounterFilter -View $view -Text '*'
        $view.Count | Should -Be 0
        Set-PerfCounterFilter -View $view -Text "' OR 1=1"
        $view.Count | Should -Be 0
    }

    It 'clears instances when WPF retains a current item that has been filtered away' {
        $view = [System.Data.DataView]::new($model.Counters)
        $ui = @{
            CounterGrid = [pscustomobject]@{ CurrentItem = $view[0] }
            InstanceGrid = [pscustomobject]@{ ItemsSource = @('stale instance') }
            SelectedCounter = [pscustomobject]@{ Text = $view[0].Counter }
            Description = [pscustomobject]@{ Text = $view[0].Description }
            Status = [pscustomobject]@{ Text = '' }
        }
        $state = @{
            Model = $model
            CounterView = $view
            InstanceView = $view
            SelectedId = $view[0].Id
            Notice = ''
        }
        Set-PerfCounterFilter -View $view -Text 'missing'
        Set-PerfSelectedCounter
        ($null -eq $ui.InstanceGrid.ItemsSource) | Should -Be $true
        ($null -eq $state.InstanceView) | Should -Be $true
        $ui.SelectedCounter.Text | Should -Be 'Select a counter above'
        $ui.Description.Text | Should -Be ''
    }
}

Describe 'Performance counter window loading' {
    BeforeEach {
        $scriptPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'Get-PerfCounterListUI.ps1'
        $tokens = $null
        $parseErrors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$tokens, [ref]$parseErrors)
        $source = Get-Content -Raw $scriptPath
        $setup = $source.Substring(0, $ast.EndBlock.Statements[-1].Extent.StartOffset)
        . ([scriptblock]::Create($setup))
        Mock Start-PerfCounterLoad {}
    }

    It 'loads once on rendering and reloads only when Refresh is clicked' {
        try
        {
            $rendered = [Windows.Window].GetMethod('OnContentRendered', [Reflection.BindingFlags]'Instance,NonPublic')
            $rendered.Invoke($window, @([EventArgs]::Empty))
            $rendered.Invoke($window, @([EventArgs]::Empty))
            $rendered.Invoke($window, @([EventArgs]::Empty))
            Should -Invoke Start-PerfCounterLoad -Times 1 -Exactly

            $ui.RefreshButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
            Should -Invoke Start-PerfCounterLoad -Times 2 -Exactly
        }
        finally
        {
            $filterTimer.Stop()
            $loadTimer.Stop()
            $window.Close()
        }
    }

    It 'preserves instance data and selection when the counter grid loses its current cell during resize' {
        Mock Get-Counter {
            [pscustomobject]@{
                CounterSetName = 'Test'
                Description = 'Resize test'
                Paths = @('\Test\Rate')
                PathsWithInstances = @('\Test(app0)\Rate', '\Test(app1)\Rate')
            }
        }
        try
        {
            $state.Model = & $loadCounters
            $state.CounterView = [Data.DataView]::new($state.Model.Counters)
            $ui.CounterGrid.ItemsSource = $state.CounterView
            $row = $state.CounterView[0]
            $ui.CounterGrid.CurrentCell = [Windows.Controls.DataGridCellInfo]::new($row, $ui.CounterGrid.Columns[0])
            $state.InstanceView.Sort = 'InstanceName DESC'
            $instanceView = $state.InstanceView
            $ui.InstanceGrid.SelectAllCells()
            $selectedCells = $ui.InstanceGrid.SelectedCells.Count
            $selectedCells | Should -BeGreaterThan 0

            $ui.CounterGrid.CurrentCell = [Activator]::CreateInstance([Windows.Controls.DataGridCellInfo])
            Set-PerfSelectedCounter
            [object]::ReferenceEquals($ui.InstanceGrid.ItemsSource, $instanceView) | Should -BeTrue
            $ui.CounterGrid.CurrentCell = [Windows.Controls.DataGridCellInfo]::new($row, $ui.CounterGrid.Columns[0])

            [object]::ReferenceEquals($state.InstanceView, $instanceView) | Should -BeTrue
            $ui.InstanceGrid.SelectedCells.Count | Should -Be $selectedCells
            $state.InstanceView.Sort | Should -Be 'InstanceName DESC'
            Should -Invoke Start-PerfCounterLoad -Times 0 -Exactly

            $ui.CounterGrid.CurrentCell = [Activator]::CreateInstance([Windows.Controls.DataGridCellInfo])
            Set-PerfCounterFilter -View $state.CounterView -Text 'missing'
            Set-PerfSelectedCounter
            ($null -eq $ui.InstanceGrid.ItemsSource) | Should -BeTrue
            ($null -eq $state.SelectedRow) | Should -BeTrue
        }
        finally
        {
            $filterTimer.Stop()
            $loadTimer.Stop()
            $window.Close()
        }
    }

    It 'passes every cached instance or only distinct selected rows directly to the native host' {
        Mock Get-Counter {
            [pscustomobject]@{
                CounterSetName = 'Test'
                Description = ''
                Paths = @('\Test\Rate')
                PathsWithInstances = @('\Test(app0)\Rate', '\Test(app1)\Rate')
            }
        }
        Mock Show-PerformanceMonitor {}
        try
        {
            $state.Model = & $loadCounters
            $state.CounterView = [Data.DataView]::new($state.Model.Counters)
            $ui.CounterGrid.ItemsSource = $state.CounterView
            $ui.CounterGrid.CurrentCell = [Windows.Controls.DataGridCellInfo]::new($state.CounterView[0], $ui.CounterGrid.Columns[0])
            Set-PerfCounterFilter -View $state.InstanceView -Text 'app0'
            $ui.InstanceGrid.SelectAllCells()
            $ui.InstanceGrid.SelectedCells.Count | Should -BeGreaterThan 1
            @(Get-PerfSelectedInstancePath).Count | Should -Be 1

            $ui.PerfmonAllButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
            Should -Invoke Show-PerformanceMonitor -Times 1 -Exactly -ParameterFilter {
                $Counters.Count -eq 2 -and $Counters -contains '\Test(app0)\Rate' -and
                    $Counters -contains '\Test(app1)\Rate'
            }
            $ui.PerfmonSelectedButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
            Should -Invoke Show-PerformanceMonitor -Times 1 -Exactly -ParameterFilter {
                $Counters.Count -eq 1 -and $Counters[0] -eq '\Test(app0)\Rate'
            }
        }
        finally
        {
            $window.Close()
        }
    }

    It 'keeps requested CPU and RAM visible while adding separate unchecked native legend rows' {
        $form = $null
        try
        {
            $padding = @(Get-PerfMonitorPaddingCounter)
            $requested = @($padding[0].Paths[0], $padding[1].Paths[0])
            $form = Show-PerformanceMonitor -Counters $requested
            [Windows.Forms.Application]::DoEvents()
            $context = $form.Tag
            $context.Errors.Count | Should -Be 0
            $context.AddedCount | Should -Be 2
            $context.PaddingCount | Should -Be 2
            $monitor = $context.HostControl.Monitor
            $monitor.ShowLegend | Should -BeTrue
            $monitor.Counters.Count | Should -Be 4
            $requestedFound = 0
            foreach ($index in 1..4)
            {
                $item = [PerfCounterExplorer.CounterView]::new($monitor.Counters.Item($index))
                if ($requested -contains $item.Path)
                {
                    $requestedFound++
                    $item.Visible | Should -BeTrue
                }
                else
                {
                    $item.Visible | Should -BeFalse
                    $item.Selected | Should -BeFalse
                }
            }
            $requestedFound | Should -Be 2
        }
        finally
        {
            if ($null -ne $form) { $form.Close() }
            $window.Close()
        }
    }

    It 'resolves padding paths using localized Perflib names' {
        Mock Get-ItemProperty {
            [pscustomobject]@{
                Counter = @(
                    '4', 'LocalMemory', '6', 'LocalCpuTime', '24', 'LocalAvailableBytes'
                    '144', 'LocalPrivilegedTime', '238', 'LocalProcessor', '1382', 'LocalAvailableMBytes'
                )
            }
        } -ParameterFilter { $Name -eq 'Counter' -and $LiteralPath -like '*\Perflib\CurrentLanguage' }
        try
        {
            $padding = @(Get-PerfMonitorPaddingCounter)
            $padding[0].Paths[0] | Should -Be '\LocalProcessor(_Total)\LocalCpuTime'
            $padding[0].Paths[1] | Should -Be '\LocalProcessor(_Total)\LocalPrivilegedTime'
            $padding[1].Paths[0] | Should -Be '\LocalMemory\LocalAvailableMBytes'
            $padding[1].Paths[1] | Should -Be '\LocalMemory\LocalAvailableBytes'
        }
        finally { $window.Close() }
    }

}
