# The AWS provider has no Transaction Search resource, so the documented CloudFormation
# template is applied through Terraform and stays in the same state and plan.
# Account-wide: the setting applies to the whole account and region, not just this demo.
# CloudFormation requires Transaction Search to be off before it can enable it.
resource "aws_cloudformation_stack" "transaction_search" {
  name          = "${var.project}-transaction-search"
  template_body = file("${path.module}/templates/transaction-search.yaml")

  parameters = {
    IndexingPercentage = var.span_indexing_percentage
  }

  timeout_in_minutes = 20
}
