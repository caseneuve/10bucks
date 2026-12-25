-- Keyboard-first layout, focus, and regular-desktop commands.
-- Digits focus existing positions only. desktopMode opens DESKTOP: plain d creates, 1–9 send, Escape cancels.
-- With external displays disconnected, run hs.screen.mainScreen():getUUID()
-- in the Hammerspoon Console and put the result below.
local hyper = { "cmd", "alt", "ctrl", "shift" }
return {
  builtInDisplayUUID = "REPLACE-WITH-VERIFIED-BUILT-IN-DISPLAY-UUID",
  -- Rules apply after standard window eligibility checks. First match wins;
  -- bundleID/title are exact and titlePrefix is literal (all case-sensitive).
  -- An unknown field defers a rule that could still match. An empty titlePrefix
  -- matches any known title. Actions: manage, exclude, nativeFullscreenOnCreate.
  rules = {
    -- { match = { bundleID = "com.example.App", titlePrefix = "Utility: " }, action = "exclude" },
    -- Request fullscreen only when first admitted from an AX creation event.
    -- Existing or already-admitted windows stay managed without a new request.
    -- { match = { bundleID = "com.example.App" }, action = "nativeFullscreenOnCreate" },
  },
  -- Both layouts: points on all outer sides (top below usable area), once between columns.
  -- Finite and nonnegative; clamped to fit, allowing zero-sized frames at extremes.
  -- Ratio divides the window width remaining after gaps (two columns subtract 3 gaps).
  columnGap = 0,
  -- Set any binding to false to disable it; omitted bindings use the defaults.
  hotkeys = {
    cycleLayout = { hyper, "space" },
    focusLeftGroup = { hyper, "h" },
    focusRightGroup = { hyper, "l" },
    focusPrevious = { hyper, "k" },
    focusNext = { hyper, "j" },
    focusManagedPrevious = { hyper, "'" },
    chooseLayout = { hyper, "w" }, -- open the searchable layout chooser
    chooseWindow = { hyper, ";" }, -- search discovered windows, including eligible minimized and fullscreen windows
    moveFocusedToOtherGroup = { hyper, "o" },
    swapGroups = { hyper, "g" },
    resizeLeft = { hyper, "[" },
    resizeRight = { hyper, "]" },
    resetRatio = { hyper, "=" },
    reflow = { hyper, "r" },
    desktopMode = { hyper, "d" },
    focusDesktop1 = { hyper, "1" },
    focusDesktop2 = { hyper, "2" },
    focusDesktop3 = { hyper, "3" },
    focusDesktop4 = { hyper, "4" },
    focusDesktop5 = { hyper, "5" },
    focusDesktop6 = { hyper, "6" },
    focusDesktop7 = { hyper, "7" },
    focusDesktop8 = { hyper, "8" },
    focusDesktop9 = { hyper, "9" },
    focusPreviousDesktop = { hyper, "0" },
    focusNextDisplay = { hyper, "u" },
    focusNextDesktop = { hyper, "n" },
    focusPreviousDesktopPosition = { hyper, "p" },
  },
}
