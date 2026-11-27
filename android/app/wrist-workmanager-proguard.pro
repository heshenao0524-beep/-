# Room 2.5 used by WorkManager loads this generated database constructor via reflection.
-keepclassmembers class androidx.work.impl.WorkDatabase_Impl {
    public <init>();
}
