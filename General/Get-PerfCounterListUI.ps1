#requires -Version 5.1
<#
.SYNOPSIS
    Browse performance counters and their instances in one Windows window.
.DESCRIPTIOON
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
    
    A standalone alternative to Get-PerfCounterList.ps1. Counter discovery runs in
    the background; subsequent searches use cached data, not Get-Counter.
    Search terms are literal, case-insensitive, and ANDed across all visible fields.
    Resizing or moving focus preserves the browsed counter and its instance view.
    Open all or selected instance paths in a hosted native System Monitor.
    Closing the explorer closes its monitor windows.
    Native monitor legends include unchecked CPU and RAM rows to provide more room.
    Run elevated to include counter sets that require administrative access.
    Requires Windows and an STA PowerShell host (Windows PowerShell 5.1 or PowerShell 7).
.EXAMPLE
    powershell.exe -STA -File .\Get-PerfCounterListUI.ps1
.EXAMPLE
    pwsh.exe -STA -File .\Get-PerfCounterListUI.ps1
#>
[CmdletBinding()]
param()

function Set-PerfCounterFilter
{
    param(
        [System.Data.DataView]$View,
        [string]$Text
    )

    $clauses = foreach ($term in [regex]::Split($Text.Trim(), '\s+'))
    {
        if ($term.Length -eq 0) { continue }
        $escaped = [regex]::Replace($term, "[\[\]*%']", {
            param($match)
            if ($match.Value -eq "'") { "''" }
            else { '[' + $match.Value + ']' }
        })
        "[SearchText] LIKE '%$escaped%'"
    }
    $View.RowFilter = $clauses -join ' AND '
}

function New-PerfInstanceTable
{
    param(
        [System.Data.DataRowView]$Counter,
        [string[]]$Paths
    )

    $table = [System.Data.DataTable]::new()
    $table.CaseSensitive = $false
    foreach ($name in 'InstanceName', 'CounterInstance', 'CounterSetName', 'CounterName', 'Description', 'SearchText')
    {
        [void]$table.Columns.Add($name, [string])
    }
    foreach ($path in $Paths)
    {
        $objectPath = $path.Substring(0, $path.LastIndexOf('\'))
        $start = $objectPath.IndexOf('(')
        $end = $objectPath.LastIndexOf(')')
        $instanceName = ''
        if ($start -ge 0 -and $end -gt $start)
        {
            $instanceName = $objectPath.Substring($start + 1, $end - $start - 1)
        }
        $values = @($instanceName, $path, $Counter.CounterSetName, $Counter.CounterName, $Counter.Description)
        [void]$table.Rows.Add([object[]]($values + ($values -join ' ')))
    }
    return ,$table
}

$loadCounters = {
    $sets = @(Get-Counter -ListSet * -ErrorAction Continue -ErrorVariable discoveryErrors)
    $table = [System.Data.DataTable]::new()
    $table.CaseSensitive = $false
    [void]$table.Columns.Add('Id', [int])
    foreach ($name in 'CounterSetName', 'CounterName', 'Counter', 'Description', 'SearchText')
    {
        [void]$table.Columns.Add($name, [string])
    }
    [void]$table.Columns.Add('InstanceCount', [int])
    $instances = @{}
    $id = 0
    foreach ($set in $sets)
    {
        # Index once by the literal leaf name, rather than regex-scanning every
        # instance path for every counter (names can contain regex metacharacters).
        $byName = @{}
        foreach ($path in $set.PathsWithInstances)
        {
            $name = $path.Substring($path.LastIndexOf('\') + 1)
            if (-not $byName.ContainsKey($name))
            {
                $byName[$name] = [System.Collections.Generic.List[string]]::new()
            }
            $byName[$name].Add($path)
        }
        foreach ($path in $set.Paths)
        {
            $name = $path.Substring($path.LastIndexOf('\') + 1)
            $paths = [string[]]@()
            if ($byName.ContainsKey($name)) { $paths = $byName[$name].ToArray() }
            $instances[$id] = $paths
            $searchText = '{0} {1} {2} {3} {4}' -f $set.CounterSetName, $name, $path, $set.Description, $paths.Count
            [void]$table.Rows.Add($id, $set.CounterSetName, $name, $path, $set.Description, $searchText, $paths.Count)
            $id++
        }
    }
    [pscustomobject]@{
        Counters = $table
        Instances = $instances
        Errors = @($discoveryErrors | ForEach-Object { $_.ToString() })
    }
}

if ($env:OS -ne 'Windows_NT') { throw 'This UI requires Windows.' }
if ([Threading.Thread]::CurrentThread.ApartmentState -ne 'STA')
{
    throw 'Start an STA host: powershell.exe -STA -File .\Get-PerfCounterListUI.ps1 (or pwsh.exe -STA -File ...).'
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Data

[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Performance Counter Explorer" Width="1400" Height="900"
        MinWidth="850" MinHeight="550" WindowStartupLocation="CenterScreen"
        Background="#F3F4F6" FontFamily="Segoe UI" FontSize="13">
  <Window.Resources>
    <Style TargetType="DataGrid">
      <Setter Property="AutoGenerateColumns" Value="False"/>
      <Setter Property="IsReadOnly" Value="True"/>
      <Setter Property="CanUserAddRows" Value="False"/>
      <Setter Property="CanUserDeleteRows" Value="False"/>
      <Setter Property="SelectionMode" Value="Extended"/>
      <Setter Property="SelectionUnit" Value="CellOrRowHeader"/>
      <Setter Property="ClipboardCopyMode" Value="IncludeHeader"/>
      <Setter Property="EnableRowVirtualization" Value="True"/>
      <Setter Property="EnableColumnVirtualization" Value="True"/>
      <Setter Property="VirtualizingPanel.IsVirtualizingWhenGrouping" Value="True"/>
      <Setter Property="ScrollViewer.CanContentScroll" Value="True"/>
      <Setter Property="GridLinesVisibility" Value="Horizontal"/>
      <Setter Property="RowBackground" Value="White"/>
      <Setter Property="AlternatingRowBackground" Value="#F8FAFC"/>
      <Setter Property="BorderBrush" Value="#CBD5E1"/>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Padding" Value="8,5"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/>
    </Style>
  </Window.Resources>
  <Grid Margin="14">
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="3*" MinHeight="130"/>
      <RowDefinition Height="9"/>
      <RowDefinition Height="2*" MinHeight="130"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>
    <DockPanel Margin="0,0,0,10">
      <Button x:Name="RefreshButton" DockPanel.Dock="Right" Content="Refresh counters" Padding="12,5"/>
      <StackPanel>
        <TextBlock Text="Performance Counter Explorer" FontSize="23" FontWeight="SemiBold"/>
        <TextBlock Text="Select a counter to browse instances below. Drag the divider to resize the panes." Foreground="#475569"/>
      </StackPanel>
    </DockPanel>
    <DockPanel Grid.Row="1" Margin="0,0,0,7">
      <TextBlock Text="Filter Counters" FontWeight="SemiBold" VerticalAlignment="Center" Margin="0,0,12,0"/>
      <Button x:Name="ClearCounterSearch" DockPanel.Dock="Right" Content="Clear" Padding="10,3" Margin="6,0,0,0"/>
      <TextBox x:Name="CounterSearch" AutomationProperties.Name="Filter Counters"
               ToolTip="Search all counter fields. Separate terms with spaces; all terms must match. Ctrl+F focuses this box."/>
    </DockPanel>
    <DataGrid x:Name="CounterGrid" Grid.Row="2" AutomationProperties.Name="Counters">
      <DataGrid.Columns>
        <DataGridTextColumn Header="Counter set" Binding="{Binding CounterSetName}" Width="220"/>
        <DataGridTextColumn Header="Counter name" Binding="{Binding CounterName}" Width="280"/>
        <DataGridTextColumn Header="Instances" Binding="{Binding InstanceCount}" Width="80"/>
        <DataGridTextColumn Header="Counter path" Binding="{Binding Counter}" Width="400"/>
        <DataGridTextColumn Header="Description" Binding="{Binding Description}" Width="500"/>
      </DataGrid.Columns>
    </DataGrid>
    <GridSplitter Grid.Row="3" Height="7" HorizontalAlignment="Stretch" VerticalAlignment="Center"
                  Background="#CBD5E1" ResizeDirection="Rows" ResizeBehavior="PreviousAndNext"/>
    <Grid Grid.Row="4">
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="*"/>
      </Grid.RowDefinitions>
      <TextBox x:Name="SelectedCounter" IsReadOnly="True" BorderThickness="0" Background="Transparent"
               FontWeight="SemiBold" Text="Select a counter above" Padding="0,2" Margin="0,0,0,3"/>
      <TextBox x:Name="Description" Grid.Row="1" IsReadOnly="True" TextWrapping="Wrap" MaxHeight="75"
               VerticalScrollBarVisibility="Auto" BorderThickness="0" Background="Transparent" Padding="0,2"
               Margin="0,0,0,5"/>
      <DockPanel Grid.Row="2" Margin="0,0,0,7">
        <TextBlock Text="Filter Instances" FontWeight="SemiBold" VerticalAlignment="Center" Margin="0,0,12,0"/>
        <Button x:Name="ClearInstanceSearch" DockPanel.Dock="Right" Content="Clear" Padding="10,3" Margin="6,0,0,0"/>
        <TextBox x:Name="InstanceSearch" AutomationProperties.Name="Filter Instances"
                 ToolTip="Search the selected counter's instances. All space-separated terms must match."/>
      </DockPanel>
      <WrapPanel Grid.Row="3" Margin="0,0,0,7">
        <Button x:Name="PerfmonAllButton" Content="PerfMon: all instances" Padding="10,5" Margin="0,0,6,0"
                ToolTip="Open every instance of the current counter, regardless of the instance filter."/>
        <Button x:Name="PerfmonSelectedButton" Content="PerfMon: selected instances" Padding="10,5" Margin="0,0,6,0"
                ToolTip="Select cells or row headers in the instances grid; each distinct instance is added once."/>
      </WrapPanel>
      <DataGrid x:Name="InstanceGrid" Grid.Row="4" AutomationProperties.Name="Instances">
        <DataGrid.Columns>
          <DataGridTextColumn Header="Instance" Binding="{Binding InstanceName}" Width="200"/>
          <DataGridTextColumn Header="Instance path" Binding="{Binding CounterInstance}" Width="600"/>
          <DataGridTextColumn Header="Counter set" Binding="{Binding CounterSetName}" Width="220"/>
          <DataGridTextColumn Header="Counter name" Binding="{Binding CounterName}" Width="280"/>
          <DataGridTextColumn Header="Description" Binding="{Binding Description}" Width="500"/>
        </DataGrid.Columns>
      </DataGrid>
    </Grid>
    <StackPanel Grid.Row="5" Margin="0,8,0,0">
      <TextBlock x:Name="Status" Text="Loading counters..." TextWrapping="Wrap"/>
      <TextBlock Text="Ctrl+F: find counters | Esc: clear focused search | Row header: select row | Ctrl/Shift: multi-select | Ctrl+C: copy selected cells with headers | Right-click: copy field"
                 Foreground="#475569" FontSize="11" TextWrapping="Wrap" Margin="0,4,0,0"/>
    </StackPanel>
  </Grid>
</Window>
'@

$window = [Windows.Markup.XamlReader]::Load([System.Xml.XmlNodeReader]::new($xaml))
$ui = @{}
foreach ($name in 'RefreshButton', 'ClearCounterSearch', 'CounterSearch', 'CounterGrid',
    'SelectedCounter', 'Description', 'ClearInstanceSearch', 'InstanceSearch', 'InstanceGrid', 'Status',
    'PerfmonAllButton', 'PerfmonSelectedButton')
{
    $ui[$name] = $window.FindName($name)
}
$state = @{
    CounterView = $null
    InstanceView = $null
    Model = $null
    Worker = $null
    Pending = $null
    Notice = ''
    SelectedId = -1
    SelectedRow = $null
    MonitorForms = [System.Collections.Generic.List[object]]::new()
}

function Get-PerfSelectedInstancePath
{
    $seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($cell in $ui.InstanceGrid.SelectedCells)
    {
        if ($cell.Item -is [System.Data.DataRowView] -and
            $null -ne $state.InstanceView -and $state.InstanceView.IndexOf($cell.Item) -ge 0 -and
            $seen.Add($cell.Item.CounterInstance))
        {
            $cell.Item.CounterInstance
        }
    }
}

function Get-PerfMonitorPaddingCounter
{
    $names = (Get-ItemProperty -LiteralPath `
        'Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Perflib\CurrentLanguage' `
        -Name Counter -ErrorAction Stop).Counter
    $localized = @{}
    # Perflib IDs are stable; display names vary with the Windows language.
    foreach ($id in '4', '6', '24', '144', '238', '1382')
    {
        $index = [Array]::IndexOf($names, $id)
        if ($index -lt 0 -or $index + 1 -ge $names.Count)
        {
            throw "Cannot find localized CPU/RAM counter name for Perflib ID $id."
        }
        $localized[$id] = $names[$index + 1]
    }
    [pscustomobject]@{
        Kind = 'CPU'
        Paths = @(
            '\{0}(_Total)\{1}' -f $localized['238'], $localized['6']
            '\{0}(_Total)\{1}' -f $localized['238'], $localized['144']
        )
    }
    [pscustomobject]@{
        Kind = 'RAM'
        Paths = @(
            '\{0}\{1}' -f $localized['4'], $localized['1382']
            '\{0}\{1}' -f $localized['4'], $localized['24']
        )
    }
}

function Show-PerformanceMonitor
{
    param(
        [Parameter(Mandatory)][string[]]$Counters,
        [string]$Title = 'Performance Monitor'
    )

    if ($Counters.Count -eq 0) { throw 'Select at least one counter path.' }
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing, WindowsFormsIntegration
    if (-not ('PerfCounterExplorer.PerfMonHost' -as [type]))
    {
        $references = @(
            [Windows.Forms.AxHost].Assembly.Location
            [ComponentModel.Component].Assembly.Location
        ) | Select-Object -Unique
        Add-Type -ReferencedAssemblies $references -TypeDefinition @'
namespace PerfCounterExplorer
{
    public class PerfMonHost : System.Windows.Forms.AxHost
    {
        public PerfMonHost() : base("C4D2D8E0-D1DD-11CE-940F-008029004347") {}
        public object Monitor { get { return GetOcx(); } }
    }
}
'@
    }
    if (-not ('PerfCounterExplorer.CounterView' -as [type]))
    {
        # CounterItem exposes IUnknown rather than an automation interface.
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace PerfCounterExplorer
{
    // Keep the inherited ICounterItem methods in their native vtable order.
    [ComImport, Guid("eefcd4e1-ea1c-4435-b7f4-e341ba03b4f9"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface ICounterItem2
    {
        double GetCurrentValue();
        void SetColor(int color);
        int GetColor();
        void SetWidth(int width);
        int GetWidth();
        void SetLineStyle(int style);
        int GetLineStyle();
        void SetScaleFactor(int scale);
        int GetScaleFactor();
        [return: MarshalAs(UnmanagedType.BStr)] string GetPath();
        void GetValue(out double value, out int status);
        void GetStatistics(out double max, out double min, out double average, out int status);
        void SetSelected([MarshalAs(UnmanagedType.VariantBool)] bool selected);
        [return: MarshalAs(UnmanagedType.VariantBool)] bool GetSelected();
        void SetVisible([MarshalAs(UnmanagedType.VariantBool)] bool visible);
        [return: MarshalAs(UnmanagedType.VariantBool)] bool GetVisible();
    }
    public class CounterView
    {
        private readonly ICounterItem2 item;
        public CounterView(object counter) { item = (ICounterItem2)counter; }
        public string Path { get { return item.GetPath(); } }
        public bool Visible { get { return item.GetVisible(); } set { item.SetVisible(value); } }
        public bool Selected { get { return item.GetSelected(); } set { item.SetSelected(value); } }
    }
}
'@
    }

    $form = [Windows.Forms.Form]::new()
    try
    {
        $form.Text = $Title
        $form.Width = 1200
        $form.Height = 800
        $form.MinimumSize = [Drawing.Size]::new(800, 600)
        $form.StartPosition = 'CenterScreen'
        $statusBox = [Windows.Forms.TextBox]::new()
        $statusBox.Dock = 'Bottom'
        $statusBox.ReadOnly = $true
        $statusBox.Multiline = $true
        $statusBox.ScrollBars = 'Vertical'
        $statusBox.Height = 32
        $statusBox.Text = 'Initializing native System Monitor...'
        $hostControl = [PerfCounterExplorer.PerfMonHost]::new()
        $hostControl.Dock = 'Fill'
        $hostControl.BeginInit()
        $form.Controls.Add($hostControl)
        $form.Controls.Add($statusBox)
        $hostControl.EndInit()
        $form.Tag = @{
            HostControl = $hostControl
            Counters = $Counters
            Title = $Title
            Status = $statusBox
            AddedCount = 0
            PaddingCount = 0
            Errors = [System.Collections.Generic.List[string]]::new()
        }
        $form.Add_Shown({
            param($control)
            $context = $control.Tag
            try
            {
                $monitor = $context.HostControl.Monitor
                $monitor.Reset()
                $monitor.GraphTitle = $context.Title
                $monitor.ShowHorizontalGrid = $true
                $monitor.ShowLegend = $true
                $monitor.ShowToolbar = $true
                $monitor.ShowValueBar = $true
                $monitor.ManualUpdate = $false
                $monitor.UpdateInterval = 2
                $existing = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
                foreach ($counter in $context.Counters)
                {
                    try
                    {
                        $item = [PerfCounterExplorer.CounterView]::new($monitor.Counters.Add($counter))
                        [void]$existing.Add($counter)
                        [void]$existing.Add($item.Path)
                        $context.AddedCount++
                    }
                    catch
                    {
                        $message = "Cannot add counter ${counter}: $($_.Exception.Message)"
                        $context.Errors.Add($message)
                        Write-Warning $message
                    }
                }
                try
                {
                    foreach ($padding in Get-PerfMonitorPaddingCounter)
                    {
                        foreach ($counter in $padding.Paths)
                        {
                            if ($existing.Contains($counter)) { continue }
                            try
                            {
                                $item = [PerfCounterExplorer.CounterView]::new($monitor.Counters.Add($counter))
                                $item.Visible = $false
                                $item.Selected = $false
                                [void]$existing.Add($counter)
                                $context.PaddingCount++
                                break
                            }
                            catch
                            {
                                $message = "Cannot add unchecked $($padding.Kind) counter ${counter}: $($_.Exception.Message)"
                                $context.Errors.Add($message)
                                Write-Warning $message
                            }
                        }
                    }
                }
                catch
                {
                    $message = 'Cannot add unchecked CPU/RAM legend rows: ' + $_.Exception.Message
                    $context.Errors.Add($message)
                    Write-Warning $message
                }
                $context.Status.Text = 'Monitoring {0} of {1} requested path(s), plus {2} unchecked CPU/RAM legend rows. Sample interval: 2 seconds.' -f `
                    $context.AddedCount, $context.Counters.Count, $context.PaddingCount
            }
            catch
            {
                $context.Errors.Add($_.Exception.Message)
                Write-Warning $_.Exception.Message
                $context.Status.Text = 'Could not initialize native System Monitor.'
            }
            if ($context.Errors.Count -gt 0)
            {
                $context.Status.ForeColor = [Drawing.Color]::Firebrick
                $context.Status.Height = 100
                $context.Status.AppendText([Environment]::NewLine + ($context.Errors -join [Environment]::NewLine))
            }
        })
        $form.Add_FormClosed({
            param($control)
            [void]$state.MonitorForms.Remove($control)
            $control.Dispose()
        })
        [void]$state.MonitorForms.Add($form)
        [Windows.Forms.Integration.WindowsFormsHost]::EnableWindowsFormsInterop()
        $form.Show()
        return $form
    }
    catch
    {
        [void]$state.MonitorForms.Remove($form)
        $form.Dispose()
        throw
    }
}

function Open-PerfmonCounter
{
    param([switch]$AllInstances)

    try
    {
        if ($null -eq $state.SelectedRow) { throw 'Select a counter first.' }
        $paths = @(Get-PerfSelectedInstancePath)
        if ($AllInstances)
        {
            $paths = @($state.Model.Instances[$state.SelectedId])
            if ($paths.Count -eq 0) { $paths = @($state.SelectedRow.Counter) }
        }
        if ($paths.Count -eq 0) { throw 'Select instance cells or row headers first, or use PerfMon: all instances.' }
        [void](Show-PerformanceMonitor -Counters $paths -Title ('Performance Monitor - {0}' -f $state.SelectedRow.Counter))
        $ui.Status.Text = "Opening native System Monitor for $($paths.Count) counter path(s). See its status for loading results."
    }
    catch
    {
        [void][Windows.MessageBox]::Show($window, $_.Exception.Message, 'Could not open PerfMon')
    }
}

$ui.PerfmonAllButton.Add_Click({ Open-PerfmonCounter -AllInstances })
$ui.PerfmonSelectedButton.Add_Click({ Open-PerfmonCounter })

function Update-PerfStatus
{
    if ($null -eq $state.Model) { return }
    $instanceCount = 0
    if ($null -ne $state.InstanceView) { $instanceCount = $state.InstanceView.Count }
    $ui.Status.Text = '{0:N0} / {1:N0} counters | {2:N0} matching instances. {3}' -f `
        $state.CounterView.Count, $state.Model.Counters.Rows.Count, $instanceCount, $state.Notice
}

function Set-PerfSelectedCounter
{
    $row = $ui.CounterGrid.CurrentItem
    # Losing the active cell during resize must not discard the browsed counter.
    if ($row -isnot [System.Data.DataRowView]) { $row = $state.SelectedRow }
    if ($null -eq $row -or $row -isnot [System.Data.DataRowView] -or
        $state.CounterView.IndexOf($row) -lt 0)
    {
        $state.SelectedId = -1
        $state.SelectedRow = $null
        $state.InstanceView = $null
        $ui.InstanceGrid.ItemsSource = $null
        $ui.SelectedCounter.Text = 'Select a counter above'
        $ui.Description.Text = ''
    }
    elseif ($state.SelectedId -ne $row.Id)
    {
        $state.SelectedId = $row.Id
        $state.SelectedRow = $row
        $ui.SelectedCounter.Text = $row.Counter
        $ui.Description.Text = $row.Description
        $table = New-PerfInstanceTable -Counter $row -Paths $state.Model.Instances[$row.Id]
        $state.InstanceView = [System.Data.DataView]::new($table)
        Set-PerfCounterFilter -View $state.InstanceView -Text $ui.InstanceSearch.Text
        $ui.InstanceGrid.ItemsSource = $state.InstanceView
    }
    Update-PerfStatus
}

function Copy-PerfText
{
    param([string]$Text)
    try { [Windows.Clipboard]::SetText($Text) }
    catch
    {
        [void][Windows.MessageBox]::Show($window, "Could not copy to the clipboard: $($_.Exception.Message)", 'Copy failed')
    }
}

function Add-PerfGridCopyMenu
{
    param([Windows.Controls.DataGrid]$Grid)

    $menu = [Windows.Controls.ContextMenu]::new()
    $menu.PlacementTarget = $Grid
    $Grid.ContextMenu = $menu
    $Grid.Add_PreviewMouseRightButtonDown({
        param($control, $routedEvent)
        $cell = $routedEvent.OriginalSource
        while ($null -ne $cell -and $cell -isnot [Windows.Controls.DataGridCell])
        {
            if ($cell -is [Windows.Media.Visual] -or $cell -is [Windows.Media.Media3D.Visual3D])
            {
                $cell = [Windows.Media.VisualTreeHelper]::GetParent($cell)
            }
            else { $cell = [Windows.LogicalTreeHelper]::GetParent($cell) }
        }
        $control.ContextMenu.Tag = $null
        if ($null -ne $cell -and $cell.DataContext -is [System.Data.DataRowView])
        {
            $control.ContextMenu.Tag = [pscustomobject]@{
                Row = $cell.DataContext
                Column = $cell.Column
            }
        }
    })
    $menu.Add_Opened({
        param($control)
        $control.Items.Clear()
        $target = $control.Tag
        if ($null -eq $target) { $control.IsOpen = $false; return }
        $item = [Windows.Controls.MenuItem]::new()
        $item.Header = 'Copy cell'
        $item.Tag = [string]$target.Row[$target.Column.Binding.Path.Path]
        $item.Add_Click({ param($control) Copy-PerfText -Text $control.Tag })
        [void]$control.Items.Add($item)
        foreach ($column in $control.PlacementTarget.Columns | Sort-Object DisplayIndex)
        {
            $item = [Windows.Controls.MenuItem]::new()
            $item.Header = 'Copy {0}' -f $column.Header
            $item.Tag = [string]$target.Row[$column.Binding.Path.Path]
            $item.Add_Click({ param($control) Copy-PerfText -Text $control.Tag })
            [void]$control.Items.Add($item)
        }
        $item = [Windows.Controls.MenuItem]::new()
        $item.Header = 'Copy selected cells (Ctrl+C)'
        $item.Command = [Windows.Input.ApplicationCommands]::Copy
        $item.CommandTarget = $control.PlacementTarget
        [void]$control.Items.Add($item)
    })
}

Add-PerfGridCopyMenu -Grid $ui.CounterGrid
Add-PerfGridCopyMenu -Grid $ui.InstanceGrid
$ui.CounterGrid.Add_CurrentCellChanged({ Set-PerfSelectedCounter })

$filterTimer = [Windows.Threading.DispatcherTimer]::new()
$filterTimer.Interval = [TimeSpan]::FromMilliseconds(160)
$filterTimer.Add_Tick({
    $filterTimer.Stop()
    if ($null -ne $state.CounterView)
    {
        Set-PerfCounterFilter -View $state.CounterView -Text $ui.CounterSearch.Text
        Set-PerfSelectedCounter
    }
    if ($null -ne $state.InstanceView)
    {
        Set-PerfCounterFilter -View $state.InstanceView -Text $ui.InstanceSearch.Text
    }
    Update-PerfStatus
})
$searchChanged = { $filterTimer.Stop(); $filterTimer.Start() }
$ui.CounterSearch.Add_TextChanged($searchChanged)
$ui.InstanceSearch.Add_TextChanged($searchChanged)
$ui.ClearCounterSearch.Add_Click({ $ui.CounterSearch.Clear(); [void]$ui.CounterSearch.Focus() })
$ui.ClearInstanceSearch.Add_Click({ $ui.InstanceSearch.Clear(); [void]$ui.InstanceSearch.Focus() })
$window.Add_PreviewKeyDown({
    param($control, $keyEvent)
    if ($keyEvent.Key -eq 'F' -and
        ([Windows.Input.Keyboard]::Modifiers -band [Windows.Input.ModifierKeys]::Control))
    {
        [void]$ui.CounterSearch.Focus()
        $ui.CounterSearch.SelectAll()
        $keyEvent.Handled = $true
    }
    elseif ($keyEvent.Key -eq 'Escape' -and
        ($ui.CounterSearch.IsKeyboardFocused -or $ui.InstanceSearch.IsKeyboardFocused))
    {
        $keyEvent.OriginalSource.Clear()
        $keyEvent.Handled = $true
    }
})

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
$adminNotice = ''
if (-not $isAdmin) { $adminNotice = 'Run elevated for the full list. ' }

function Start-PerfCounterLoad
{
    $ui.RefreshButton.IsEnabled = $false
    $ui.CounterGrid.IsEnabled = $false
    $ui.InstanceGrid.IsEnabled = $false
    $ui.Status.Text = 'Loading counters in the background... ' + $adminNotice
    $state.Worker = [PowerShell]::Create()
    [void]$state.Worker.AddScript($loadCounters.ToString())
    $state.Pending = $state.Worker.BeginInvoke()
    $loadTimer.Start()
}

$loadTimer = [Windows.Threading.DispatcherTimer]::new()
$loadTimer.Interval = [TimeSpan]::FromMilliseconds(100)
$loadTimer.Add_Tick({
    if (-not $state.Pending.IsCompleted) { return }
    $loadTimer.Stop()
    try
    {
        $result = $state.Worker.EndInvoke($state.Pending)
        if ($result.Count -ne 1 -or $null -eq $result[0].Counters)
        {
            throw 'Counter discovery did not return a counter list.'
        }
        $state.Model = $result[0]
        $state.SelectedId = -1
        $state.SelectedRow = $null
        $state.InstanceView = $null
        $ui.InstanceGrid.ItemsSource = $null
        $ui.SelectedCounter.Text = 'Select a counter above'
        $ui.Description.Text = ''
        $state.Notice = $adminNotice
        if ($state.Model.Errors.Count -gt 0)
        {
            $state.Notice += 'Some counters could not be read; see the discovery warning.'
            $detail = $state.Model.Errors -join [Environment]::NewLine
            Write-Warning $detail
            [void][Windows.MessageBox]::Show($window, $detail, 'Counter discovery warning')
        }
        $state.CounterView = [System.Data.DataView]::new($state.Model.Counters)
        Set-PerfCounterFilter -View $state.CounterView -Text $ui.CounterSearch.Text
        $ui.CounterGrid.ItemsSource = $state.CounterView
        Update-PerfStatus
    }
    catch
    {
        $ui.Status.Text = 'Counter discovery failed. Use Refresh counters to retry.'
        Write-Warning $_.Exception.Message
        [void][Windows.MessageBox]::Show($window, $_.Exception.Message, 'Counter discovery failed')
    }
    finally
    {
        $state.Worker.Dispose()
        $state.Worker = $null
        $ui.RefreshButton.IsEnabled = $true
        $ui.CounterGrid.IsEnabled = $true
        $ui.InstanceGrid.IsEnabled = $true
    }
})
$ui.RefreshButton.Add_Click({ Start-PerfCounterLoad })
$initialLoadHandler = [System.EventHandler]{
    # ContentRendered can fire again after layout changes; discovery is startup-only.
    $window.Remove_ContentRendered($initialLoadHandler)
    [void]$ui.CounterSearch.Focus()
    Start-PerfCounterLoad
}
$window.Add_ContentRendered($initialLoadHandler)

try
{
    [void]$window.ShowDialog()
}
finally
{
    $filterTimer.Stop()
    $loadTimer.Stop()
    foreach ($form in $state.MonitorForms.ToArray()) { $form.Close() }
    if ($null -ne $state.Worker)
    {
        $state.Worker.Stop()
        $state.Worker.Dispose()
    }
}
