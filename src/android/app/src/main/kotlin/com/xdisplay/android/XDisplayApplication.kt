package com.xdisplay.android

import android.app.Application

class XDisplayApplication : Application() {
    lateinit var links: LinkManager
        private set

    override fun onCreate() {
        super.onCreate()
        links = LinkManager(this)
    }
}
