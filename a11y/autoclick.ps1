# Windows. Run: powershell -ExecutionPolicy Bypass -File autoclick.ps1
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
$AE = [System.Windows.Automation.AutomationElement]
$label = '^(allow|continue|approve|accept)\b'
$dialog = 'Chat Confirmation Dialog'
$walker = [System.Windows.Automation.TreeWalker]::RawViewWalker
$isButton = New-Object System.Windows.Automation.PropertyCondition(
  $AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)
$isChromeWindow = New-Object System.Windows.Automation.PropertyCondition(
  $AE::ClassNameProperty, 'Chrome_WidgetWin_1')

while ($true) {
  $codePids = @(Get-Process -Name 'Code', 'Code - Insiders' -ErrorAction SilentlyContinue).Id
  foreach ($window in $AE::RootElement.FindAll('Children', $isChromeWindow)) {
    try {
      if ($codePids -notcontains $window.Current.ProcessId) { continue }
      foreach ($button in $window.FindAll('Descendants', $isButton)) {
        if ($button.Current.Name -notmatch $label) { continue }
        $parent = $walker.GetParent($button)
        if ($parent -and $parent.Current.Name.StartsWith($dialog)) {
          $button.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
          Write-Output "clicked `"$($button.Current.Name)`""
        }
      }
    } catch {
      # The UI changed while we were walking it.
    }
  }
  Start-Sleep -Seconds 1
}
