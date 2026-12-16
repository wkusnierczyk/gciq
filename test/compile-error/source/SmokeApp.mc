// The pass app with a syntax error: it does not compile, and the smoke tests (`smoke_tests` in test/lib.sh) expect the tester to fail at compilation.
import Toybox.Application;
import Toybox.Lang;
import Toybox.Test;
import Toybox.WatchUi;

class SmokeApp extends Application.AppBase {

    function initialize() {
        AppBase.initialize();
    }

    function getInitialView() as [WatchUi.Views] or [WatchUi.Views, WatchUi.InputDelegates] {
        return [new WatchUi.View()];
    }

}

(:test)
function smokeTestPasses(logger as Test.Logger) as Boolean {
    Test.assertEqual(1 + 1, 2)
    return true;
}
