package app.contrail

import android.app.Application
import android.content.Context
import app.contrail.platform.Alerts
import app.contrail.platform.Graph

class ContrailApp : Application() {
    private val alerts by lazy { Alerts(this) }
    /** Built when something first needs it: a reminder going off doesn't. */
    val graph: Graph by lazy { Graph(this, alerts) }

    override fun onCreate() {
        super.onCreate()
        alerts.makeChannels()
    }
}

val Context.graph: Graph get() = (applicationContext as ContrailApp).graph
