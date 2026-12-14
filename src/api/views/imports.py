from django.http import StreamingHttpResponse
from django.utils import timezone
from django_celery_beat.models import PeriodicTask
from rest_framework import serializers, status
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from api.serializers.imports import (
    GoodreadsShelvesSerializer,
    ImportResolveSerializer,
    ImportSerializer,
    LiveActivitySerializer,
)
from api.services import import_runs as run_service
from api.services.imports import (
    TASKS_BY_SOURCE,
    goodreads_shelves,
    queue_import,
    schedule_owner,
    task_status,
)
from integrations import exports, import_runs
from integrations.imports.helpers import MediaImportError


class ImportsView(APIView):
    """Import history and schedules."""

    permission_classes = [IsAuthenticated]

    def get(self, request):
        return Response(request.user.get_import_tasks())


class ImportSourceView(APIView):
    """Queue a once-only import."""

    permission_classes = [IsAuthenticated]

    def post(self, request, source):
        if source not in TASKS_BY_SOURCE:
            return Response(status=status.HTTP_404_NOT_FOUND)
        serializer = ImportSerializer(data=request.data, context={"source": source})
        serializer.is_valid(raise_exception=True)
        return Response(
            queue_import(source, request.user, serializer.validated_data, request.FILES),
            status=status.HTTP_202_ACCEPTED,
        )


class GoodreadsShelvesView(APIView):
    """Say which shelves in a Goodreads export need their owner to say what they are."""

    permission_classes = [IsAuthenticated]

    def post(self, request):
        serializer = GoodreadsShelvesSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        try:
            shelves = goodreads_shelves(serializer.validated_data["file"])
        except MediaImportError as error:
            raise serializers.ValidationError({"file": str(error)}) from error
        return Response({"shelves": shelves})


class ImportTaskView(APIView):
    """Poll import task status."""

    permission_classes = [IsAuthenticated]

    def get(self, request, task_id):
        result = task_status(task_id, request.user, request)
        if result is None:
            return Response(status=status.HTTP_404_NOT_FOUND)
        return Response(result)


class ImportLiveActivityView(APIView):
    """Keep the Live Activity token of an import the app is following."""

    permission_classes = [IsAuthenticated]

    def post(self, request, task_id):
        if not run_service.has_task(task_id, request.user):
            return Response(status=status.HTTP_404_NOT_FOUND)
        serializer = LiveActivitySerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        run_service.register_live_activity(task_id, request.user, serializer.validated_data)
        return Response(status=status.HTTP_204_NO_CONTENT)


class ImportSourcesView(APIView):
    """Each file import source, its newest run and what earlier imports brought in."""

    permission_classes = [IsAuthenticated]

    def get(self, request):
        return Response(run_service.sources(request.user, request))


class ImportRunsView(APIView):
    """The user's import runs, newest first."""

    permission_classes = [IsAuthenticated]

    def get(self, request):
        source = request.query_params.get("source") or None
        return Response({"results": run_service.run_list(request.user, request, source=source)})


class ImportRunView(APIView):
    """One import run, with the titles it couldn't find and its notes."""

    permission_classes = [IsAuthenticated]

    def get(self, request, run_id):
        detail = run_service.run_detail(run_id, request.user, request)
        if detail is None:
            return Response(status=status.HTTP_404_NOT_FOUND)
        return Response(detail)


class ImportUnmatchedResolveView(APIView):
    """Put a title an import couldn't find on the title the user chose."""

    permission_classes = [IsAuthenticated]

    def post(self, request, unmatched_id):
        if not run_service.has_unmatched(unmatched_id, request.user):
            return Response(status=status.HTTP_404_NOT_FOUND)
        serializer = ImportResolveSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        result = run_service.resolve(unmatched_id, request.user, serializer.validated_data, request)
        if result is None:
            return Response(status=status.HTTP_404_NOT_FOUND)
        return Response(result)


class ImportReplacePreviewView(APIView):
    """What replacing with a file from this source would remove."""

    permission_classes = [IsAuthenticated]

    def get(self, request, source):
        if source not in import_runs.SOURCES:
            return Response(status=status.HTTP_404_NOT_FOUND)
        return Response(run_service.replace_preview(source, request.user, request))


class ImportScheduleView(APIView):
    """Delete an import schedule owned by current user."""

    permission_classes = [IsAuthenticated]

    def delete(self, request, schedule_id):
        schedule = PeriodicTask.objects.filter(id=schedule_id).first()
        if schedule is not None and schedule_owner(schedule) == request.user.id:
            schedule.delete()
        return Response(status=status.HTTP_204_NO_CONTENT)


class ExportCSVView(APIView):
    """Stream CSV export."""

    permission_classes = [IsAuthenticated]

    def get(self, request):
        now = timezone.localtime()
        return StreamingHttpResponse(
            streaming_content=exports.generate_rows(request.user),
            content_type="text/csv",
            headers={"Content-Disposition": f'attachment; filename="spine_{now}.csv"'},
        )
