from django.contrib.admin.apps import AdminConfig


class CurbWatchAdminConfig(AdminConfig):
    default_site = "core.admin_site.CurbWatchAdminSite"
